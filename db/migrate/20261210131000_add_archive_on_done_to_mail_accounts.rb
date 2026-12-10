# frozen_string_literal: true

class AddArchiveOnDoneToMailAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :mail_accounts, :archive_on_done, :boolean, default: false, null: false
  end
end
