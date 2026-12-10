# frozen_string_literal: true

class AddKeywordTombstones < ActiveRecord::Migration[8.1]
  def change
    add_column :mail_labels, :removed_at, :datetime
    add_index :mail_labels, [ :mail_account_id, :thread_key, :removed_at ], name: "index_mail_labels_on_account_thread_removed"

    change_column_null :mail_thread_statuses, :status, true
    add_column :mail_thread_statuses, :removed_statuses, :json, default: [], null: false
  end
end
