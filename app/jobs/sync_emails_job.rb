# frozen_string_literal: true

class SyncEmailsJob < ApplicationJob
  queue_as :default
  skip_in_demo

  # The mail page asks for a sync every minute in every open tab. One sync per account at a time is enough.
  GROUP = "MailSync"

  limits_concurrency key: ->(mail_account_id) { mail_account_id }, group: GROUP, duration: 15.minutes, on_conflict: :discard

  def perform(mail_account_id)
    mail_account = Mails::Account.find_by(id: mail_account_id)
    return if mail_account.nil? || mail_account.waiting_after_refused_login?

    before = shown(mail_account)
    service = ::ImapSyncService.new(mail_account)
    service.sync_folders
    service.sync_inbox(limit: 50)
    past_inbox = true
    before = announce_if_changed(mail_account, before)
    service.sync_sent(limit: 50)

    mail_account.other_folders_to_sync.each do |folder|
      service.sync_folder(folder, limit: 50)
    end

    mail_account.broadcast_unread_mail
    mail_account.sync_finished!
    synced = true
  # Every failure is shown on the account, or the mail page says "Syncing..." forever.
  # A rejected login is tried again after a while (EncryptedPassword#waiting_after_refused_login?), a server that can't be reached
  # is tried again on the next scheduled sync. Unexpected failures still fail the job, so they can be looked into.
  # A connection the server drops, while connecting or halfway, is a server that can't be reached too.
  rescue ::ImapSyncService::ConnectionError, ::ImapSyncService::AuthenticationError, *::ImapSyncService::UNREACHABLE => e
    Rails.logger.error("Mail sync failed for account #{mail_account_id}: #{e.message}")
    mail_account.mark_sync_error!(e.message)
    mail_account.sync_broke_off!(e.message) if past_inbox
  rescue StandardError => e
    mail_account&.mark_sync_error!(e.message)
    mail_account.sync_broke_off!(e.message) if past_inbox
    raise
  ensure
    # Mail that came in, and what another mail program did (Mails::SyncEvents)
    record_events(service, complete: synced.present?)
    # The pages that have the mailbox open draw it again when the sync brought
    # something they show (Tool#announce_change), also when it stopped halfway
    mail_account.tool.announce_change if before && shown(mail_account) != before
  end

  # What a mailbox's page shows of an account, as far as a sync changes it: its mail,
  # its folders, and that the last sync went wrong
  def self.shown(mail_account)
    [ mail_account.messages.pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(updated_at)")),
      mail_account.labels.active.pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(updated_at)")),
      mail_account.thread_statuses.active.pick(Arel.sql("COUNT(*)"), Arel.sql("MAX(updated_at)")),
      mail_account.reload.slice(:synced_folders, :archive_folder, :folder_prefix, :sync_error, :supports_keywords), mail_account.sync_stopped? ]
  end

  private
    def announce_if_changed(mail_account, before)
      now = shown(mail_account)
      mail_account.tool.announce_change if now != before
      now
    end

    # Writing down what the run saw never hides how the run itself went
    def record_events(service, complete:)
      service&.record_events(complete: complete)
    rescue StandardError => error
      raise if Rails.env.local?

      Rails.error.report(error, handled: true)
    end

    def shown(mail_account) = self.class.shown(mail_account)
end
