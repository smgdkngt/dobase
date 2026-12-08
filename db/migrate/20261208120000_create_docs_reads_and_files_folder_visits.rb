# frozen_string_literal: true

class CreateDocsReadsAndFilesFolderVisits < ActiveRecord::Migration[8.1]
  def change
    create_table :docs_reads do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :document, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :read_at, null: false
    end
    add_index :docs_reads, %i[user_id document_id], unique: true

    create_table :files_folder_visits do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :folder, null: false, foreign_key: { to_table: :file_folders, on_delete: :cascade }
      t.datetime :visited_at, null: false
    end
    add_index :files_folder_visits, %i[user_id folder_id], unique: true
  end
end
