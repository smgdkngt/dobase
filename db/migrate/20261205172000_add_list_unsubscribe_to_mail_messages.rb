# frozen_string_literal: true

class AddListUnsubscribeToMailMessages < ActiveRecord::Migration[8.1]
  def change
    add_column :mail_messages, :list_unsubscribe, :text
  end
end
