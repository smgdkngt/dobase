# frozen_string_literal: true

class CreateFileSearch < ActiveRecord::Migration[8.1]
  def up
    create_virtual_table :file_search, :fts5, [ "name", "folder_path", "body", "tokenize='unicode61 remove_diacritics 2'" ]

    execute <<~SQL
      WITH RECURSIVE folder_paths(id, path) AS (
        SELECT id, name FROM file_folders WHERE parent_id IS NULL
        UNION ALL
        SELECT f.id, fp.path || '/' || f.name
        FROM file_folders f
        JOIN folder_paths fp ON f.parent_id = fp.id
      )
      INSERT INTO file_search (rowid, name, folder_path, body)
      SELECT i.id, coalesce(i.name, ''), coalesce(fp.path, ''), ''
      FROM file_items i
      LEFT JOIN folder_paths fp ON fp.id = i.folder_id
    SQL
  end

  def down
    drop_table :file_search
  end
end
