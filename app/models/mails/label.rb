# frozen_string_literal: true

require "digest"

module Mails
  class Label < ApplicationRecord
    self.table_name = "mail_labels"

    MAX_NAME_LENGTH = 64

    # Conversation statuses synced to IMAP as keywords (never \Flagged or Apple flag bits)
    STATUS_KEYWORDS = {
      "picked_up" => "$Opgepakt",
      "waiting_on_us" => "$WachtOpOns",
      "waiting_on_other" => "$WachtOpAnder",
      "done" => "$Klaar"
    }.freeze

    KEYWORD_STATUSES = STATUS_KEYWORDS.invert.transform_keys(&:downcase).freeze

    # Mail-client flags/keywords that are not user labels (ignored on sync).
    # Any keyword starting with "$" (except STATUS_KEYWORDS) is also ignored automatically.
    IGNORED_KEYWORDS = %w[
      junk
      nonjunk
      notjunk
      forwarded
      mdnsent
      phishing
      notphishing
      $junk
      $notjunk
      $forwarded
      $mdnsent
      $mailflagbit0
      $mailflagbit1
      $mailflagbit2
      $phishing
      $notphishing
      $important
      $hasattachment
      $muted
    ].to_set.freeze

    # RFC 3501 / RFC 9051 atom-specials plus control characters and non-ASCII bytes
    ATOM_SPECIALS = /[\x00-\x20\x7F()\{\}"\\%*\]]/

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"

    normalizes :name, with: ->(value) { value.to_s.squish }

    validates :thread_key, presence: true
    validates :name, presence: true, length: { maximum: MAX_NAME_LENGTH },
      uniqueness: { scope: %i[mail_account_id thread_key], case_sensitive: false }
    validate :name_maps_to_valid_label_keyword

    scope :active, -> { where(removed_at: nil) }
    scope :removed, -> { where.not(removed_at: nil) }
    scope :alphabetical, -> { order(Arel.sql("LOWER(name) ASC"), :id) }

    # Maps a readable Dobase label name to a valid RFC 3501 / RFC 9051 IMAP keyword atom.
    # Spaces become underscores, Latin accents are transliterated, and atom-specials
    # (`( ) { " \ % * ]`), control chars and non-ASCII bytes are stripped. Non-Latin names
    # with no ASCII characters left receive a deterministic `u-<hash>` atom so they still
    # round-trip cleanly on IMAP servers.
    def self.to_imap_atom(name)
      raw = text(name).strip
      return nil if raw.empty?

      transliterated = ActiveSupport::Inflector.transliterate(raw, "")
      atom = transliterated
        .gsub(/\s+/, "_")
        .gsub(ATOM_SPECIALS, "")
        .gsub(/\A_+|_+\z/, "")

      if atom.empty?
        return nil unless raw.match?(/[^\x00-\x7F]/)

        atom = "u-#{Digest::SHA256.hexdigest(raw.downcase)[0, 12]}"
      end

      atom = "#{atom}_" if atom.casecmp?("NIL")
      atom
    end

    def self.valid_imap_atom?(atom)
      value = atom.to_s
      value.present? && value.ascii_only? && !value.match?(ATOM_SPECIALS) && !value.casecmp?("NIL")
    end

    def self.status_keyword(status)
      STATUS_KEYWORDS[status.to_s]
    end

    def self.status_for_keyword(flag)
      return nil if flag.is_a?(Symbol)

      raw = flag.to_s.strip
      return nil if raw.empty? || raw.start_with?("\\")

      KEYWORD_STATUSES[raw.downcase]
    end

    def self.ignored_flag?(flag)
      return true if flag.is_a?(Symbol)

      raw = flag.to_s.strip
      return true if raw.empty? || raw.start_with?("\\")

      down = raw.downcase
      return false if KEYWORD_STATUSES.key?(down)

      raw.start_with?("$") || IGNORED_KEYWORDS.include?(down)
    end

    # Splits an IMAP FLAGS array into status keywords (in order) and custom keywords.
    # A flag from the server comes as bytes (ASCII-8BIT); a keyword is ASCII, or UTF-8
    # where a server allows more. What isn't text becomes nothing.
    def self.text(value)
      string = value.to_s
      return string if string.encoding == Encoding::UTF_8 && string.valid_encoding?

      string.dup.force_encoding(Encoding::UTF_8).scrub("")
    end

    def self.extract_from_flags(flags)
      statuses = []
      keywords = []
      seen_statuses = Set.new
      seen_keywords = Set.new

      Array(flags).each do |flag|
        next if ignored_flag?(flag)

        raw = text(flag).strip
        if (mapped = status_for_keyword(raw))
          unless seen_statuses.include?(mapped)
            seen_statuses.add(mapped)
            statuses << mapped
          end
          next
        end

        down = raw.downcase
        next if seen_keywords.include?(down)

        seen_keywords.add(down)
        keywords << raw
      end

      { status: statuses.first, statuses: statuses, keywords: keywords }
    end

    # Loads sorted label names per thread_key for a list page in one query.
    def self.names_by_thread(account, thread_keys)
      keys = thread_keys.compact_blank.uniq
      return {} if keys.empty?

      active
        .where(mail_account_id: account.id, thread_key: keys)
        .alphabetical
        .pluck(:thread_key, :name)
        .each_with_object({}) do |(thread_key, name), map|
          (map[thread_key] ||= []) << name
        end
    end

    # Distinct label names in use across the account, sorted alphabetically.
    def self.account_names(account)
      active
        .where(mail_account_id: account.id)
        .distinct
        .pluck(:name)
        .sort_by(&:downcase)
    end

    # Imports custom IMAP keywords onto a conversation without duplicating labels that
    # already map to the same IMAP atom (e.g. "Needs review" <-> "Needs_review") and
    # respecting tombstones for labels removed in Dobase until the server drops them.
    def self.import_from_imap(account, thread_key, keywords, reconcile_removed: true)
      return if thread_key.blank?

      keyword_list = Array(keywords)
      existing = where(mail_account_id: account.id, thread_key: thread_key).to_a
      return if existing.empty? && keyword_list.empty?

      present_atoms = keyword_list.filter_map { |kw| to_imap_atom(kw)&.downcase }.to_set
      active_rows, removed_rows = existing.partition { |label| label.removed_at.nil? }

      blocked_atoms = Set.new
      removed_rows.each do |tombstone|
        atom_down = tombstone.imap_atom&.downcase
        if atom_down.present? && present_atoms.include?(atom_down)
          blocked_atoms.add(atom_down)
        elsif reconcile_removed
          tombstone.destroy!
        elsif atom_down.present?
          blocked_atoms.add(atom_down)
        end
      end

      return if keyword_list.empty?

      existing_atoms = active_rows.filter_map { |label| label.imap_atom&.downcase }.to_set
      account_by_atom = nil

      keyword_list.each do |keyword|
        next if ignored_flag?(keyword) || status_for_keyword(keyword)

        atom = to_imap_atom(keyword)
        next if atom.blank?

        atom_down = atom.downcase
        next if existing_atoms.include?(atom_down) || blocked_atoms.include?(atom_down)
        next if atom_down.start_with?("$") || KEYWORD_STATUSES.key?(atom_down) || IGNORED_KEYWORDS.include?(atom_down)

        account_by_atom ||= account_names(account).each_with_object({}) do |label_name, map|
          mapped = to_imap_atom(label_name)&.downcase
          map[mapped] ||= label_name if mapped
        end

        readable_name = account_by_atom[atom_down] || keyword.to_s.squish.first(MAX_NAME_LENGTH)
        create_or_find_by!(mail_account_id: account.id, thread_key: thread_key, name: readable_name)
        existing_atoms.add(atom_down)
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
        next
      end
    end

    # Drops tombstones whose IMAP keyword is no longer reported by the server.
    def self.reconcile_removed_from_imap(account, thread_key, keywords)
      return if thread_key.blank?

      tombstones = removed.where(mail_account_id: account.id, thread_key: thread_key).to_a
      return if tombstones.empty?

      present_atoms = Array(keywords).filter_map { |kw| to_imap_atom(kw)&.downcase }.to_set
      tombstones.each do |tombstone|
        atom_down = tombstone.imap_atom&.downcase
        tombstone.destroy! if atom_down.blank? || !present_atoms.include?(atom_down)
      end
    end

    def imap_atom
      self.class.to_imap_atom(name)
    end

    private

    def name_maps_to_valid_label_keyword
      return if name.blank?

      if name.include?('"')
        errors.add(:name, _("cannot contain double quotes"))
        return
      end

      atom = imap_atom
      if atom.blank?
        errors.add(:name, _("must contain letters or numbers"))
        return
      end

      down = atom.downcase
      if down.start_with?("$") || KEYWORD_STATUSES.key?(down) || IGNORED_KEYWORDS.include?(down)
        errors.add(:name, _("is reserved for mail system flags"))
      end
    end
  end
end
