# frozen_string_literal: true

class AddInstallationPeopleManagement < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :admin, :boolean, default: false, null: false
    add_column :users, :deactivated_at, :datetime

    create_table :installations do |t|
      t.boolean :open_registration
      t.timestamps
    end

    create_table :account_invitations do |t|
      t.string :email, null: false
      t.string :token, null: false
      t.bigint :invited_by_id, null: false
      t.string :status, default: "pending", null: false
      t.datetime :expires_at, null: false
      t.datetime :accepted_at
      t.timestamps

      t.index :token, unique: true
      t.index :invited_by_id
      t.index :email, unique: true, where: "status = 'pending'", name: "idx_account_invitations_pending"
    end

    add_foreign_key :account_invitations, :users, column: :invited_by_id, on_delete: :cascade
  end
end
