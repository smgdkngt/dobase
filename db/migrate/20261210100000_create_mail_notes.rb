# frozen_string_literal: true

class CreateMailNotes < ActiveRecord::Migration[8.1]
  def change
    create_table :mail_notes do |t|
      t.references :mail_account, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.string :thread_key, null: false
      t.references :user, foreign_key: { on_delete: :nullify }
      t.text :body, null: false
      t.string :status
      t.string :via
      t.boolean :agent, default: false, null: false
      t.timestamps
    end

    add_index :mail_notes, [ :mail_account_id, :thread_key, :created_at ]
  end
end
