# frozen_string_literal: true

# What each folder's message numbers (UIDs) are good for: the UIDVALIDITY the server gave the folder,
# by the folder's name here. A folder that says another one has been numbered anew (ImapSyncService).
class AddUidValiditiesToMailAccounts < ActiveRecord::Migration[8.1]
  def up
    add_column :mail_accounts, :uid_validities, :text
  end

  # Not remove_column: SQLite makes the table anew for that, which deletes what refers to it
  def down
    execute "ALTER TABLE mail_accounts DROP COLUMN uid_validities"
  end
end
