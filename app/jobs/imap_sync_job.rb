# frozen_string_literal: true

class ImapSyncJob < ApplicationJob
  queue_as :default
  skip_in_demo

  # Changes to one account's mail on its server are made one at a time, in the order they
  # were asked for: an undo moves mail back by its Message-ID, which finds nothing while
  # the move it undoes hasn't been made yet. Solid Queue holds a job back while another
  # of the account's runs and lets the held ones go in turn. A job tried again is queued
  # anew, behind the ones held meanwhile. SyncDraftJob takes its turn among these.
  # duration: how long a job that never finished (a process killed) holds the others up.
  ONE_ACCOUNT_AT_A_TIME = { group: "mail_server", duration: 5.minutes }.freeze
  limits_concurrency to: 1, key: ->(mail_account_id, *) { mail_account_id }, **ONE_ACCOUNT_AT_A_TIME
  # Tried again for a few minutes while the mail server can't be reached. After that the
  # change stays unmade there. The waits are the same for every change, so changes to the
  # same mail (trashed, then restored) are tried again in the order they were made.
  retry_on ImapSyncService::Unreachable, wait: :polynomially_longer, jitter: 0, attempts: 5 do |job, error|
    Rails.logger.error("Gave up on #{job.arguments.second} for mail account #{job.arguments.first}: #{error.message}")
  end

  # The numbering its UIDs are from goes with a job, also when it is tried again later: a server
  # that was away may have numbered its folders anew meanwhile (ImapSyncService#renumbered?)
  def serialize
    super.merge("uid_validities" => @uid_validities ||= Mails::Account.find_by(id: arguments.first)&.uid_validities)
  end

  def deserialize(job_data)
    super
    @uid_validities = job_data["uid_validities"]
  end

  def perform(mail_account_id, action, uid, folder, *args)
    mail_account = Mails::Account.find_by(id: mail_account_id)
    return unless mail_account

    service = ImapSyncService.new(mail_account, uid_validities: @uid_validities)

    case action
    when "mark_as_read"
      service.mark_as_read(uid, folder: folder)
    when "mark_as_unread"
      service.mark_as_unread(uid, folder: folder)
    when "set_starred"
      starred = args.first
      service.set_starred(uid, starred, folder: folder)
    when "set_flag_by_message_id"
      flag, on, message_id = args
      service.set_flag_by_message_id(message_id, flag, on, folder: folder)
    when "update_thread_keywords"
      targets_by_folder, add, remove = args
      service.update_thread_keywords(targets_by_folder, add: add, remove: remove)
    when "update_keywords"
      add, remove = args
      service.update_keywords(uid, add: add, remove: remove, folder: folder)
    when "update_keywords_by_message_id"
      add, remove, message_id = args
      service.update_keywords_by_message_id(message_id, add: add, remove: remove, folder: folder)
    when "move_to_folder"
      destination = args.first
      service.move_to_folder(uid, source_folder: folder, destination_folder: destination)
    when "move_to_folder_by_message_id"
      destination, message_id = args
      service.move_to_folder_by_message_id(message_id, source_folder: folder, destination_folder: destination)
    when "delete_message"
      # Mail that was restored while this waited for the server, and has its UID again, stays
      uids = Array(uid) - mail_account.messages.not_trashed.where(folder: folder, uid: uid).pluck(:uid)
      service.delete_message(uids, folder: folder) if uids.any?
    when "delete_message_by_message_id"
      # So does mail that had no UID when it was trashed. In the archive folder it's the copy that goes.
      restored = folder != mail_account.archive_folder &&
        mail_account.messages.not_trashed.where(folder: folder, message_id: args.first).where.not(uid: nil).exists?
      service.delete_message_by_message_id(args.first, folder: folder) unless restored
    when "delete_draft"
      service.delete_draft(uid, message_id: args.first)
    end
  end
end
