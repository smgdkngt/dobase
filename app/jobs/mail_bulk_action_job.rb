# frozen_string_literal: true

class MailBulkActionJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 100

  limits_concurrency to: 1, key: ->(mail_account_id, *) { mail_account_id }, group: "mail_bulk", duration: 10.minutes

  def perform(mail_account_id, action, folder: nil, query: nil, in_folder: nil, target_folder: nil, user_id: nil, access_token_id: nil, time_zone: nil, max_id: nil)
    account = Mails::Account.find_by(id: mail_account_id)
    return unless account&.tool&.active?

    if access_token_id
      access_token = AccessToken.find_by(id: access_token_id)
      return unless access_token && !access_token.expired? && access_token.write?
      return if action == "delete" || (action == "trash" && !account.server_trash?)
    end

    user = access_token&.user || (User.find_by(id: user_id) if user_id)
    return unless user&.active? && account.tool.accessible_by?(user)

    Time.use_zone(time_zone.presence || Time.zone) do
      current_attrs = access_token ? { access_token: access_token } : { session: Session.new(user: user) }
      Current.set(**current_attrs) do
        ids = account.select_all_message_ids(
          folder: folder,
          query: query,
          in_folder: in_folder,
          expand_conversations: !%w[star unstar].include?(action),
          max_id: max_id
        )
        return if ids.empty?

        resolved_target = account.folder_to_move_to(target_folder) if action == "move_to_folder"
        return if action == "move_to_folder" && resolved_target.nil?

        Event.signal_once do
          ids.each_slice(BATCH_SIZE) do |batch_ids|
            apply_batch(account, action, account.messages.where(id: batch_ids), target_folder: resolved_target)
          end
        end

        account.broadcast_unread_mail
        account.tool.announce_change
      end
    end
  end

  private

  def apply_batch(account, action, batch, target_folder: nil)
    case action
    when "trash"
      account.trash(batch.to_a)
    when "restore"
      account.restore(batch.trashed.to_a)
    when "archive"
      account.archive(batch.to_a)
    when "unarchive"
      account.unarchive(batch.to_a)
    when "junk"
      account.mark_as_junk(batch.not_draft.to_a)
    when "not_junk"
      account.not_junk(batch.to_a)
    when "mark_read", "mark_unread"
      account.set_read(batch.to_a, action == "mark_read")
    when "star", "unstar"
      account.set_starred(batch.to_a, action == "star")
    when "move_to_folder"
      account.move(batch.to_a, target_folder)
    when "delete"
      account.delete_for_good(batch.trashed.to_a)
    end
  end
end
