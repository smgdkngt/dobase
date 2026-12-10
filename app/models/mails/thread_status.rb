# frozen_string_literal: true

module Mails
  # Stores a conversation's status imported from IMAP keywords ($Opgepakt, $WachtOpOns,
  # $WachtOpAnder, $Klaar) when Dobase does not have a note status for that thread.
  # A Dobase note status always takes precedence over this table.
  class ThreadStatus < ApplicationRecord
    self.table_name = "mail_thread_statuses"

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"

    validates :thread_key, presence: true, uniqueness: { scope: :mail_account_id }
    validates :status, presence: true, inclusion: { in: Mails::Note::STATUSES }

    def self.statuses_for(account, thread_keys)
      keys = thread_keys.compact_blank.uniq
      return {} if keys.empty?

      where(mail_account_id: account.id, thread_key: keys).pluck(:thread_key, :status).to_h
    end

    def self.record_from_imap(account, thread_key, status)
      return if thread_key.blank? || !status.in?(Mails::Note::STATUSES)
      return if account.notes.where(thread_key: thread_key).with_status.exists?

      record = find_or_initialize_by(mail_account_id: account.id, thread_key: thread_key)
      record.update!(status: status) if record.new_record? || record.status != status
    rescue ActiveRecord::RecordNotUnique
      where(mail_account_id: account.id, thread_key: thread_key).update_all(status: status, updated_at: Time.current)
    end
  end
end
