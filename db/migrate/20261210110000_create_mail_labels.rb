# frozen_string_literal: true

class CreateMailLabels < ActiveRecord::Migration[8.1]
  def change
    create_table :mail_labels do |t|
      t.references :mail_account, null: false, foreign_key: { on_delete: :cascade }
      t.string :thread_key, null: false
      t.string :name, null: false
      t.timestamps
    end

    add_index :mail_labels, [ :mail_account_id, :thread_key, :name ], unique: true
    add_index :mail_labels, [ :mail_account_id, :name ]

    create_table :mail_thread_statuses do |t|
      t.references :mail_account, null: false, foreign_key: { on_delete: :cascade }
      t.string :thread_key, null: false
      t.string :status, null: false
      t.timestamps
    end

    add_index :mail_thread_statuses, [ :mail_account_id, :thread_key ], unique: true

    add_column :mail_accounts, :supports_keywords, :boolean
  end
end
