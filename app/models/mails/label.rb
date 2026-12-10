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

    # Mail-client flags/keywords that are not user labels (ignored on sync)
    IGNORED_KEYWORDS = %w[
      $junk
      $notjunk
      $forwarded
      $mdnsent
      $mailflagbit0
      $mailflagbit1
      $mailflagbit2
      nonjunk
      junk
      $phishing
    ].to_set.freeze

    # RFC 3501 / RFC 9051 atom-specials plus control characters and non-ASCII bytes
    ATOM_SPECIALS = /[\x00-\x20\x7F()\{\}"\\%*\]]/

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"

    normalizes :name, with: ->(value) { value.to_s.squish }

    validates :thread_key, presence: true
    validates :name, presence: true, length: { maximum: MAX_NAME_LENGTH },
      uniqueness: { scope: %i[mail_account_id thread_key], case_sensitive: false }
    validate :name_maps_to_valid_label_keyword

    scope :alphabetical, -> { order(Arel.sql("LOWER(name) ASC"), :id) }

    # Maps a readable Dobase label name to a valid RFC 3501 / RFC 9051 IMAP keyword atom.
    # Spaces become underscores, Latin accents are transliterated, and atom-specials
    # (`( ) { " \ % * ]`), control chars and non-ASCII bytes are stripped. Non-Latin names
    # with no ASCII characters left receive a deterministic `u-<hash>` atom so they still
    # round-trip cleanly on IMAP servers.
    def self.to_imap_atom(name)
      raw = name.to_s.strip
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
      raw.empty? || raw.start_with?("\\") || IGNORED_KEYWORDS.include?(raw.downcase)
    end

    # Splits an IMAP FLAGS array into a status (if any status keyword is present) and custom keywords.
    def self.extract_from_flags(flags)
      status = nil
      keywords = []
      seen = Set.new

      Array(flags).each do |flag|
        next if ignored_flag?(flag)

        raw = flag.to_s.strip
        if (mapped = status_for_keyword(raw))
          status ||= mapped
          next
        end

        down = raw.downcase
        next if seen.include?(down)

        seen.add(down)
        keywords << raw
      end

      { status: status, keywords: keywords }
    end

    # Loads sorted label names per thread_key for a list page in one query.
    def self.names_by_thread(account, thread_keys)
      keys = thread_keys.compact_blank.uniq
      return {} if keys.empty?

      where(mail_account_id: account.id, thread_key: keys)
        .alphabetical
        .pluck(:thread_key, :name)
        .each_with_object({}) do |(thread_key, name), map|
          (map[thread_key] ||= []) << name
        end
    end

    # Distinct label names in use across the account, sorted alphabetically.
    def self.account_names(account)
      where(mail_account_id: account.id)
        .distinct
        .pluck(:name)
        .sort_by(&:downcase)
    end

    # Imports custom IMAP keywords onto a conversation without duplicating labels that
    # already map to the same IMAP atom (e.g. "Needs review" <-> "Needs_review").
    def self.import_from_imap(account, thread_key, keywords)
      return if thread_key.blank? || keywords.blank?

      existing = where(mail_account_id: account.id, thread_key: thread_key).pluck(:name)
      existing_atoms = existing.map { |name| to_imap_atom(name)&.downcase }.compact.to_set
      account_by_atom = nil

      keywords.each do |keyword|
        atom = to_imap_atom(keyword)
        next if atom.blank?

        atom_down = atom.downcase
        next if existing_atoms.include?(atom_down)
        next if KEYWORD_STATUSES.key?(atom_down) || IGNORED_KEYWORDS.include?(atom_down)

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

    def imap_atom
      self.class.to_imap_atom(name)
    end

    private

    def name_maps_to_valid_label_keyword
      return if name.blank?

      atom = imap_atom
      if atom.blank?
        errors.add(:name, "must contain letters or numbers")
        return
      end

      down = atom.downcase
      if KEYWORD_STATUSES.key?(down) || IGNORED_KEYWORDS.include?(down)
        errors.add(:name, "is reserved for mail system flags")
      end
    end
  end
end
