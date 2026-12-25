# frozen_string_literal: true

# When the last accepted two-factor code was for, so a code counts once
class AddOtpLastUsedAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :otp_last_used_at, :integer
  end
end
