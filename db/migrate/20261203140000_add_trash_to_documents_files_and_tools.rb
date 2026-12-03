# frozen_string_literal: true

class AddTrashToDocumentsFilesAndTools < ActiveRecord::Migration[8.1]
  def change
    add_column :documents, :trashed_at, :datetime
    add_index :documents, :trashed_at

    add_column :file_items, :trashed_at, :datetime
    add_index :file_items, :trashed_at

    add_column :file_folders, :trashed_at, :datetime
    add_index :file_folders, :trashed_at

    add_column :tools, :deleted_at, :datetime
    add_index :tools, :deleted_at
  end
end
