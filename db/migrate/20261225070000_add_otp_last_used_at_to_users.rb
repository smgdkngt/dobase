# frozen_string_literal: true

# When the last accepted two-factor code was for, so a code counts once
class AddOtpLastUsedAtToUsers < ActiveRecord::Migration[8.1]
  def up
    add_column :users, :otp_last_used_at, :integer
  end

  # Not remove_column: on SQLite that makes the table anew, and dropping the old one takes
  # along what hangs on its users (invitations, who made a card)
  def down
    execute "ALTER TABLE users DROP COLUMN otp_last_used_at"
  end
end
