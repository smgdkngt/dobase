# frozen_string_literal: true

module Mails
  class SearchQuery
    TOKEN = /(?:([a-zA-Z]+):(?:"([^"]*)"|(\S+)))|"([^"]*)"|(\S+)/
    FILTER_PARAMS = %i[from to label has_attachment unread read starred before after].freeze

    attr_reader :raw, :from, :to, :labels, :has_attachment, :read, :starred, :before, :after, :terms

    def self.parse(text)
      new(raw: text.to_s.strip).tap(&:parse_raw!)
    end

    def self.params_present?(params)
      params[:q].present? || FILTER_PARAMS.any? { |key| params[key].present? }
    end

    def self.from_params(params)
      query = parse(params[:q])
      extra_tokens = []

      Array(params[:from]).each do |value|
        cleaned = value.to_s.strip
        next if cleaned.blank?

        query.add_from(cleaned)
        extra_tokens << format_token("from", cleaned)
      end

      Array(params[:to]).each do |value|
        cleaned = value.to_s.strip
        next if cleaned.blank?

        query.add_to(cleaned)
        extra_tokens << format_token("to", cleaned)
      end

      Array(params[:label]).each do |value|
        cleaned = value.to_s.strip
        next if cleaned.blank?

        query.add_label(cleaned)
        extra_tokens << format_token("label", cleaned)
      end

      if truthy?(params[:has_attachment])
        query.enable_has_attachment
        extra_tokens << "has:attachment"
      end

      if truthy?(params[:unread])
        query.set_read(false)
        extra_tokens << "is:unread"
      elsif truthy?(params[:read])
        query.set_read(true)
        extra_tokens << "is:read"
      end

      if truthy?(params[:starred])
        query.enable_starred
        extra_tokens << "is:starred"
      end

      if params[:before].present? && (date = parse_date(params[:before]))
        query.add_before(date)
        extra_tokens << "before:#{params[:before].to_s.strip}"
      end

      if params[:after].present? && (date = parse_date(params[:after]))
        query.add_after(date)
        extra_tokens << "after:#{params[:after].to_s.strip}"
      end

      query.append_raw(extra_tokens) if extra_tokens.any?
      query
    end

    def self.parse_date(value)
      text = value.to_s.strip
      case text
      when /\A(\d{4})[-\/](\d{1,2})[-\/](\d{1,2})\z/
        Date.new($1.to_i, $2.to_i, $3.to_i)
      when /\A(\d{4})[-\/](\d{1,2})\z/
        Date.new($1.to_i, $2.to_i, 1)
      when /\A(\d{4})\z/
        Date.new($1.to_i, 1, 1)
      end
    rescue Date::Error
      nil
    end

    def self.truthy?(value)
      ActiveModel::Type::Boolean.new.cast(value) == true
    end

    def self.format_token(name, value)
      value.match?(/\s/) ? %(#{name}:"#{value}") : "#{name}:#{value}"
    end

    def initialize(raw: "")
      @raw = raw.to_s
      @from = []
      @to = []
      @labels = []
      @has_attachment = false
      @read = nil
      @starred = false
      @before = []
      @after = []
      @terms = []
    end

    def parse_raw!
      @raw.scan(TOKEN) do |operator, quoted_value, bare_value, phrase, word|
        if operator
          value = quoted_value.nil? ? bare_value : quoted_value
          unless apply_operator(operator.downcase, value)
            @terms << (quoted_value.nil? ? "#{operator}:#{bare_value}" : %(#{operator}:"#{quoted_value}"))
          end
        elsif phrase
          @terms << %("#{phrase}")
        elsif word
          @terms << word
        end
      end
    end

    def add_from(value)
      @from << value
    end

    def add_to(value)
      @to << value
    end

    def add_label(value)
      @labels << value
    end

    def enable_has_attachment
      @has_attachment = true
    end

    def set_read(value)
      @read = value
    end

    def enable_starred
      @starred = true
    end

    def add_before(date)
      @before << date
    end

    def add_after(date)
      @after << date
    end

    def append_raw(tokens)
      @raw = [ @raw.presence, *tokens ].compact.join(" ")
    end

    def fts_query
      return @fts_query if defined?(@fts_query)

      @fts_query = SearchIndex.query(@terms.join(" "))
    end

    def text?
      fts_query.present?
    end

    def filters?
      @from.any? || @to.any? || @labels.any? || @has_attachment || !@read.nil? || @starred || @before.any? || @after.any?
    end

    def empty?
      !text? && !filters?
    end

    def present?
      !empty?
    end

    def apply(scope)
      return scope.none if empty?

      result = scope
      if fts_query
        result = result.joins(ActiveRecord::Base.sanitize_sql_array([ "JOIN #{SearchIndex::HITS} ON mail_hits.hit_id = mail_messages.id", fts_query ]))
      end

      result = result.where(has_attachments: true) if @has_attachment
      result = result.where(read: @read) unless @read.nil?
      result = result.where(starred: true) if @starred
      @before.each { |date| result = result.where("mail_messages.sent_at < ?", day_start(date)) }
      @after.each { |date| result = result.where("mail_messages.sent_at >= ?", day_start(date)) }

      ascii_from, unicode_from = @from.partition(&:ascii_only?)
      ascii_to, unicode_to = @to.partition(&:ascii_only?)

      ascii_from.each do |value|
        pattern = like_pattern(value)
        result = result.where(
          "LOWER(COALESCE(mail_messages.from_address, '')) LIKE ? ESCAPE '\\' OR LOWER(COALESCE(mail_messages.from_name, '')) LIKE ? ESCAPE '\\'",
          pattern, pattern
        )
      end

      ascii_to.each do |value|
        pattern = like_pattern(value)
        result = result.where(
          "LOWER(COALESCE(mail_messages.to_addresses, '')) LIKE ? ESCAPE '\\' OR " \
          "LOWER(COALESCE(mail_messages.cc_addresses, '')) LIKE ? ESCAPE '\\' OR " \
          "LOWER(COALESCE(mail_messages.bcc_addresses, '')) LIKE ? ESCAPE '\\' OR " \
          "LOWER(COALESCE(mail_messages.recipient_names, '')) LIKE ? ESCAPE '\\'",
          pattern, pattern, pattern, pattern
        )
      end

      # SQLite's LOWER() only lowercases ASCII; lowercase both sides in Ruby for non-ASCII
      if unicode_from.any?
        needles = unicode_from.map(&:downcase)
        matching_ids = result.pluck(:id, :from_address, :from_name).filter_map do |id, address, name|
          addr_down = address.to_s.downcase
          name_down = name.to_s.downcase
          id if needles.all? { |needle| addr_down.include?(needle) || name_down.include?(needle) }
        end
        result = matching_ids.any? ? result.where(id: matching_ids) : result.none
      end

      if unicode_to.any?
        needles = unicode_to.map(&:downcase)
        matching_ids = result.pluck(:id, :to_addresses, :cc_addresses, :bcc_addresses, :recipient_names).filter_map do |id, to_a, cc_a, bcc_a, names|
          haystacks = [ to_a, cc_a, bcc_a ].map { |field| field.to_s.downcase }
          if names.is_a?(Hash)
            names.each do |addr, name|
              haystacks << addr.to_s.downcase
              haystacks << name.to_s.downcase
            end
          end
          id if needles.all? { |needle| haystacks.any? { |text| text.include?(needle) } }
        end
        result = matching_ids.any? ? result.where(id: matching_ids) : result.none
      end

      result = apply_labels(result) if @labels.any?

      result
    end

    private

    def apply_labels(result)
      @labels.each do |value|
        if value.ascii_only?
          candidates = [ value.downcase ]
          atom = Label.to_imap_atom(value)
          candidates << atom.downcase if atom.present?
          candidates << value.tr("_", " ").downcase
          candidates.uniq!

          result = result.where(
            "EXISTS (SELECT 1 FROM mail_labels WHERE mail_labels.mail_account_id = mail_messages.mail_account_id " \
            "AND mail_labels.thread_key = COALESCE(NULLIF(mail_messages.thread_id, ''), mail_messages.message_id) " \
            "AND mail_labels.removed_at IS NULL " \
            "AND LOWER(mail_labels.name) IN (?))",
            candidates
          )
        else
          needle = value.downcase
          atom = Label.to_imap_atom(value)&.downcase
          matching_pairs = Label.active.where(mail_account_id: result.select(:mail_account_id).distinct)
            .pluck(:mail_account_id, :thread_key, :name)
            .select { |_, _, label_name| label_name.downcase == needle || (atom.present? && Label.to_imap_atom(label_name)&.downcase == atom) }

          if matching_pairs.any?
            clauses = matching_pairs.map { "(mail_messages.mail_account_id = ? AND COALESCE(NULLIF(mail_messages.thread_id, ''), mail_messages.message_id) = ?)" }
            binds = matching_pairs.flat_map { |account_id, thread_key, _| [ account_id, thread_key ] }
            result = result.where(clauses.join(" OR "), *binds)
          else
            result = result.none
          end
        end
      end
      result
    end

    def apply_operator(operator, value)
      case operator
      when "from"
        return false if value.blank?
        @from << value.strip
        true
      when "to"
        return false if value.blank?
        @to << value.strip
        true
      when "label"
        return false if value.blank?
        @labels << value.strip
        true
      when "has"
        return false unless %w[attachment attachments].include?(value.downcase)
        @has_attachment = true
        true
      when "is"
        case value.downcase
        when "unread"
          @read = false
          true
        when "read"
          @read = true
          true
        when "starred"
          @starred = true
          true
        else
          false
        end
      when "before"
        date = self.class.parse_date(value)
        return false unless date
        @before << date
        true
      when "after"
        date = self.class.parse_date(value)
        return false unless date
        @after << date
        true
      else
        false
      end
    end

    def like_pattern(value)
      "%#{ActiveRecord::Base.sanitize_sql_like(value.downcase)}%"
    end

    def day_start(date)
      Time.zone.local(date.year, date.month, date.day)
    end
  end
end
