# frozen_string_literal: true

class RemoveFolderMailJob < ApplicationJob
  queue_as :default

  def perform(mail_account_id, folder, user_id = nil)
    account = Mails::Account.find_by(id: mail_account_id)
    return unless account
    return if folder.in?(account.server_folders)

    return unless account.forget_folder(folder, by: User.find_by(id: user_id)).positive?

    account.broadcast_unread_mail
    account.tool.announce_change
  end
end
