# frozen_string_literal: true

module Mails
  class Note < ApplicationRecord
    self.table_name = "mail_notes"

    include PostedVia

    STATUSES = %w[picked_up waiting_on_us waiting_on_other done].freeze
    CLEAR_STATUS = "none"
    ACCEPTED_STATUSES = (STATUSES + [ CLEAR_STATUS ]).freeze
    MAX_BODY_LENGTH = 2000

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"
    # Kept when the author deletes their account (the column is nullified)
    belongs_to :user, optional: true

    normalizes :body, with: ->(value) { value.to_s.gsub("\r\n", "\n").strip }
    normalizes :status, with: ->(value) { value.to_s.strip.presence }

    before_validation { self.body = "" if body.nil? }

    validates :thread_key, presence: true
    validates :user, presence: true, on: :create
    validates :body, presence: true, unless: -> { status.present? }
    validates :body, length: { maximum: MAX_BODY_LENGTH }
    validates :status, inclusion: { in: ACCEPTED_STATUSES }, allow_nil: true

    scope :chronological, -> { order(:created_at, :id) }
    scope :with_status, -> { where.not(status: nil) }

    before_create :capture_previous_status, if: -> { status.present? }
    after_create :sync_status_keyword_on_create, if: -> { status.present? }
    after_create_commit :record_noted_event
    after_destroy :sync_status_keyword_on_destroy, if: -> { status.present? }

    # Loads the newest note with text and newest non-nil status for each thread_key on a list
    # page in one query against the [mail_account_id, thread_key, created_at] index (plus one
    # batched user preload when any notes exist). Never touches mail_messages.
    def self.summaries_for(account, thread_keys)
      keys = thread_keys.compact_blank.uniq
      return {} if keys.empty?

      notes = find_by_sql([ <<~SQL.squish, account.id, keys ])
        SELECT mail_notes.* FROM mail_notes
        INNER JOIN (
          SELECT id,
            CASE WHEN TRIM(body) != ''
              THEN ROW_NUMBER() OVER (PARTITION BY thread_key, (TRIM(body) != '') ORDER BY created_at DESC, id DESC)
            END AS rn_note,
            CASE WHEN status IS NOT NULL
              THEN ROW_NUMBER() OVER (PARTITION BY thread_key, (status IS NOT NULL) ORDER BY created_at DESC, id DESC)
            END AS rn_status
          FROM mail_notes
          WHERE mail_account_id = ? AND thread_key IN (?)
        ) ranked ON ranked.id = mail_notes.id
        WHERE ranked.rn_note = 1 OR ranked.rn_status = 1
        ORDER BY mail_notes.created_at DESC, mail_notes.id DESC
      SQL

      ActiveRecord::Associations::Preloader.new(records: notes, associations: :user).call if notes.any?

      notes.group_by(&:thread_key).transform_values do |thread_notes|
        status_note = thread_notes.find { |note| note.status.present? }
        latest_note = thread_notes.find { |note| note.body.present? }
        {
          latest_note: latest_note,
          status: status_note&.active_status,
          status_note: status_note
        }
      end
    end

    # The newest note in a chronological list that carries a status (including "none")
    def self.status_note_from(notes)
      notes.reverse_each.find { |note| note.status.present? }
    end

    # Resolves a conversation's status: if any note carries a status (including "none"),
    # that note wins (returning active_status, so nil for "none"); only when no note sets
    # a status does it fall back to a status imported from IMAP keywords.
    def self.resolve_status(status_note, synced_status: nil)
      return status_note.active_status if status_note

      block_given? ? yield : synced_status
    end

    # True when the conversation has an active status and a newer incoming message
    # (not from the account itself, not a draft) arrived after the note that set it.
    # Mail in Sent is the account's own, also when sent from an alias or another program.
    def self.status_stale?(status_note, messages, account:)
      return false unless status_note&.active_status

      newest_incoming = if messages.is_a?(ActiveRecord::Relation)
        messages.not_draft
          .where("LOWER(COALESCE(from_address, '')) != ?", account.email_address.to_s.downcase)
          .where("mail_messages.folder IS NULL OR mail_messages.folder != ?", "Sent")
          .reorder(Arel.sql("COALESCE(sent_at, created_at) DESC"), id: :desc)
          .first
      else
        messages
          .reject { |message| message.draft? || message.folder == "Sent" || message.from_address.to_s.casecmp?(account.email_address.to_s) }
          .max_by { |message| message.sent_at || message.created_at || Time.at(0) }
      end

      incoming_at = newest_incoming&.sent_at || newest_incoming&.created_at
      incoming_at.present? && incoming_at > status_note.created_at
    end

    def clears_status?
      status == CLEAR_STATUS
    end

    def status_only?
      body.blank? && status.present?
    end

    # The conversation status this note sets, or nil if it clears or leaves it unchanged
    def active_status
      status unless status.blank? || clears_status?
    end

    # The first non-blank line of the note, stripped of simple markdown markers, for the list
    def first_line(limit: 120)
      line = body.to_s.each_line.map(&:strip).find(&:present?).to_s
      line = line.gsub(/\A#+\s+/, "").gsub(/[*_`~]/, "").gsub(/\[([^\]]+)\]\([^)]+\)/, '\1')
      line.squish.truncate(limit)
    end

    # The newest message currently in this note's conversation (if any)
    def latest_message
      account.messages
        .where(thread_id: thread_key)
        .or(account.messages.where(thread_id: nil, message_id: thread_key))
        .order(sent_at: :desc, id: :desc)
        .first
    end

    private

    def capture_previous_status
      previous_note = account.notes.where(thread_key: thread_key).with_status.chronological.last
      @previous_thread_status = self.class.resolve_status(previous_note) { account.thread_statuses.active.find_by(thread_key: thread_key)&.status }
    end

    def sync_status_keyword_on_create
      if clears_status?
        ThreadStatus.record_local_change(account, thread_key, removed: STATUSES)
        account.sync_thread_keywords(thread_key, remove: Label::STATUS_KEYWORDS.values)
        return
      end

      removed_statuses = @previous_thread_status.present? && @previous_thread_status != status ? [ @previous_thread_status ] : []
      ThreadStatus.record_local_change(account, thread_key, removed: removed_statuses, active_status: status)

      new_keyword = Label.status_keyword(status)
      remove_keywords = removed_statuses.filter_map { |s| Label.status_keyword(s) }
      account.sync_thread_keywords(thread_key, add: [ new_keyword ].compact, remove: remove_keywords)
    end

    def sync_status_keyword_on_destroy
      remaining_note = account.notes.where(thread_key: thread_key).with_status.chronological.last
      current_status = self.class.resolve_status(remaining_note) { account.thread_statuses.active.find_by(thread_key: thread_key)&.status }
      destroyed_status = active_status
      return if current_status == destroyed_status

      removed_statuses = destroyed_status.present? ? [ destroyed_status ] : []
      ThreadStatus.record_local_change(account, thread_key, removed: removed_statuses, active_status: current_status)

      remove_keywords = removed_statuses.filter_map { |s| Label.status_keyword(s) }
      add_keywords = current_status.present? ? [ Label.status_keyword(current_status) ].compact : []
      account.sync_thread_keywords(thread_key, add: add_keywords, remove: remove_keywords)
    end

    def record_noted_event
      message = latest_message
      Event.record("mail.noted",
        tool: account.tool,
        record: message,
        mail_id: message&.id,
        note_id: id,
        subject: message&.normalized_subject.presence || message&.subject,
        excerpt: Event.excerpt(body),
        status: status,
        by: byline)
    end
  end
end
