# frozen_string_literal: true

module Mails
  class Note < ApplicationRecord
    self.table_name = "mail_notes"

    include PostedVia

    STATUSES = %w[picked_up waiting_on_us waiting_on_other done].freeze
    MAX_BODY_LENGTH = 2000

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"
    # Kept when the author deletes their account (the column is nullified)
    belongs_to :user, optional: true

    normalizes :body, with: ->(value) { value.to_s.strip }
    normalizes :status, with: ->(value) { value.to_s.strip.presence }

    validates :thread_key, presence: true
    validates :user, presence: true, on: :create
    validates :body, presence: true, length: { maximum: MAX_BODY_LENGTH }
    validates :status, inclusion: { in: STATUSES }, allow_nil: true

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
        {
          latest_note: thread_notes.first,
          status: thread_notes.find { |note| note.status.present? }&.status
        }
      end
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
