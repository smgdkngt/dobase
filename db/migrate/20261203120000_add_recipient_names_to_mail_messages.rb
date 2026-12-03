# frozen_string_literal: true

class AddRecipientNamesToMailMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :mail_messages, :recipient_names, :json
    add_index :mail_messages, [ :mail_account_id, :sent_at, :recipient_names ],
      where: "recipient_names IS NOT NULL",
      name: "index_mail_messages_for_recipient_names"
  end
end
