# frozen_string_literal: true

# Since when someone's address is known to be theirs (User#address_known?). Whoever is here
# already keeps what they had.
class AddEmailConfirmedAtToUsers < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :email_confirmed_at, :datetime
    execute "UPDATE users SET email_confirmed_at = CURRENT_TIMESTAMP"
  end

  # Not remove_column: on SQLite that makes the table anew, and dropping the old one takes
  # along what hangs on its users (invitations, who made a card)
  def down
    execute "ALTER TABLE users DROP COLUMN email_confirmed_at"
  end
end
