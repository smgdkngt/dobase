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

    normalizes :body, with: ->(value) { value.to_s.strip }
    normalizes :status, with: ->(value) { value.to_s.strip.presence }

    validates :thread_key, presence: true
    validates :user, presence: true, on: :create
    validates :body, presence: true, length: { maximum: MAX_BODY_LENGTH }
    validates :status, inclusion: { in: ACCEPTED_STATUSES }, allow_nil: true

    scope :chronological, -> { order(:created_at, :id) }
    scope :with_status, -> { where.not(status: nil) }

    after_create_commit :record_noted_event

    # Loads the newest note and newest non-nil status for each thread_key on a list page
    # in one query against the [mail_account_id, thread_key, created_at] index (plus one
    # batched user preload when any notes exist). Never touches mail_messages.
    def self.summaries_for(account, thread_keys)
      keys = thread_keys.compact_blank.uniq
      return {} if keys.empty?

      notes = find_by_sql([ <<~SQL.squish, account.id, keys ])
        SELECT mail_notes.* FROM mail_notes
        INNER JOIN (
          SELECT id,
            ROW_NUMBER() OVER (PARTITION BY thread_key ORDER BY created_at DESC, id DESC) AS rn_note,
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
        status = status_note&.active_status
        {
          latest_note: thread_notes.first,
          status: status,
          status_note: (status_note if status)
        }
      end
    end

    # The newest note in a chronological list that carries a status (including "none")
    def self.status_note_from(notes)
      notes.reverse_each.find { |note| note.status.present? }
    end

    # True when the conversation has an active status and a newer incoming message
    # (not from the account itself, not a draft) arrived after the note that set it.
    def self.status_stale?(status_note, messages, account:)
      return false unless status_note&.active_status

      newest_incoming = if messages.is_a?(ActiveRecord::Relation)
        messages.not_draft
          .where("LOWER(COALESCE(from_address, '')) != ?", account.email_address.to_s.downcase)
          .reorder(Arel.sql("COALESCE(sent_at, created_at) DESC"), id: :desc)
          .first
      else
        messages
          .reject { |message| message.draft? || message.from_address.to_s.casecmp?(account.email_address.to_s) }
          .max_by { |message| message.sent_at || message.created_at || Time.at(0) }
      end

      incoming_at = newest_incoming&.sent_at || newest_incoming&.created_at
      incoming_at.present? && incoming_at > status_note.created_at
    end

    def clears_status?
      status == CLEAR_STATUS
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
