# frozen_string_literal: true

module Mails
  # Stores a conversation's status imported from IMAP keywords ($Opgepakt, $WachtOpOns,
  # $WachtOpAnder, $Klaar) when Dobase does not have a note status for that thread, plus
  # tombstones (`removed_statuses`) for status keywords removed or replaced in Dobase so
  # an older server flag cannot resurrect them before the IMAP sync job runs.
  # A Dobase note status always takes precedence over this table.
  class ThreadStatus < ApplicationRecord
    self.table_name = "mail_thread_statuses"

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"

    validates :thread_key, presence: true, uniqueness: { scope: :mail_account_id }
    validates :status, inclusion: { in: Mails::Note::STATUSES }, allow_nil: true

    scope :active, -> { where.not(status: nil) }

    def self.statuses_for(account, thread_keys)
      keys = thread_keys.compact_blank.uniq
      return {} if keys.empty?

      active.where(mail_account_id: account.id, thread_key: keys).pluck(:thread_key, :status).to_h
    end

    def self.record_from_imap(account, thread_key, status)
      sync_from_imap(account, thread_key, Array(status))
    end

    # Records that Dobase changed or cleared a thread's status, tombstoning any status
    # keywords that are being removed on IMAP until the server no longer reports them.
    def self.record_local_change(account, thread_key, removed: [], active_status: nil)
      return if thread_key.blank?

      if account.keywords_local_only?
        where(mail_account_id: account.id, thread_key: thread_key).delete_all
        return
      end

      removed_list = Array(removed).map(&:to_s).select { |s| s.in?(Mails::Note::STATUSES) }
      retried = false
      begin
        record = find_or_initialize_by(mail_account_id: account.id, thread_key: thread_key)
        new_removed = (Array(record.removed_statuses).map(&:to_s) + removed_list).uniq
        new_removed.delete(active_status.to_s) if active_status.present?

        if new_removed.empty?
          record.destroy! if record.persisted?
        else
          record.status = nil
          record.removed_statuses = new_removed
          record.save! if record.new_record? || record.changed?
        end
      rescue ActiveRecord::RecordNotUnique
        raise if retried
        retried = true
        retry
      end
    end

    # Reconciles IMAP status keywords against local tombstones and Dobase note status.
    # Clears the synced status when the server no longer carries a status keyword and no
    # Dobase note sets one; clears tombstones once the server no longer carries them.
    def self.sync_from_imap(account, thread_key, statuses, reconcile_removed: true)
      return if thread_key.blank?

      present = Array(statuses).map(&:to_s).select { |s| s.in?(Mails::Note::STATUSES) }.uniq
      retried = false
      begin
        record = find_by(mail_account_id: account.id, thread_key: thread_key)
        return if record.nil? && present.empty?

        removed = Array(record&.removed_statuses).map(&:to_s)
        remaining_removed = reconcile_removed ? (removed & present) : removed
        effective_status = (present - remaining_removed).first
        has_note_status = account.notes.where(thread_key: thread_key).with_status.exists?

        new_status = if has_note_status
          nil
        elsif effective_status.present?
          effective_status
        elsif reconcile_removed
          nil
        else
          record&.status
        end

        if new_status.nil? && remaining_removed.empty?
          record&.destroy!
        else
          record ||= new(mail_account_id: account.id, thread_key: thread_key)
          record.status = new_status
          record.removed_statuses = remaining_removed
          record.save! if record.new_record? || record.changed?
        end
      rescue ActiveRecord::RecordNotUnique
        raise if retried
        retried = true
        retry
      end
    end
  end
end
