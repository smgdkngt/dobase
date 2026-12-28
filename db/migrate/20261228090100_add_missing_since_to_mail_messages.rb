# frozen_string_literal: true

# Since when mail isn't in its folder on the server, for mail that is given time to turn up again
# (ImapSyncService#number_anew)
class AddMissingSinceToMailMessages < ActiveRecord::Migration[8.1]
  def up
    add_column :mail_messages, :missing_since, :datetime
    add_index :mail_messages, [ :mail_account_id, :folder, :missing_since ], where: "missing_since IS NOT NULL", name: "index_mail_messages_missing"
  end

  # Not remove_column: SQLite makes the table anew for that, which deletes what refers to it
  def down
    remove_index :mail_messages, name: "index_mail_messages_missing"
    execute "ALTER TABLE mail_messages DROP COLUMN missing_since"
  end
end
