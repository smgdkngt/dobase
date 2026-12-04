# frozen_string_literal: true

module Files
  module SearchIndex
    BODY_LIMIT = 200_000
    WEIGHTS = "10.0, 5.0, 1.0"
    SNIPPET_MARK_START = "\u0001"
    SNIPPET_MARK_END = "\u0002"

    HITS = "(SELECT rowid AS hit_id, bm25(file_search, #{WEIGHTS}) AS hit_score, " \
           "folder_path AS hit_folder_path, " \
           "snippet(file_search, 2, char(1), char(2), '…', 20) AS hit_snippet " \
           "FROM file_search WHERE file_search MATCH ? LIMIT -1) AS file_hits"

    METADATA_ROWS = <<~SQL
      WITH RECURSIVE folder_paths(id, path) AS (
        SELECT id, name FROM file_folders WHERE parent_id IS NULL
        UNION ALL
        SELECT f.id, fp.path || '/' || f.name
        FROM file_folders f
        JOIN folder_paths fp ON f.parent_id = fp.id
      )
      SELECT i.id, coalesce(i.name, ''), coalesce(fp.path, ''), ''
      FROM file_items i
      LEFT JOIN folder_paths fp ON fp.id = i.folder_id
    SQL

    class << self
      def write(item_or_id)
        item = resolve_item(item_or_id)
        return unless item

        body = extract_body(item)
        upsert(item.id, item.name.to_s, item.folder_path.to_s, body)
      end

      def write_metadata(item_or_id, body: nil)
        item = resolve_item(item_or_id)
        return unless item

        content = body.nil? ? existing_body_for(item.id) : body.to_s
        upsert(item.id, item.name.to_s, item.folder_path.to_s, content)
      end

      def refresh_folder_paths(folder)
        sql = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, folder.tool_id, folder.id ])
          WITH RECURSIVE
            folder_paths(id, path) AS (
              SELECT id, name FROM file_folders WHERE parent_id IS NULL AND tool_id = ?
              UNION ALL
              SELECT f.id, fp.path || '/' || f.name
              FROM file_folders f
              JOIN folder_paths fp ON f.parent_id = fp.id
            ),
            subtree(id) AS (
              SELECT id FROM file_folders WHERE id = ?
              UNION ALL
              SELECT f.id FROM file_folders f JOIN subtree s ON f.parent_id = s.id
            )
          UPDATE file_search
          SET folder_path = COALESCE(
            (SELECT fp.path FROM file_items i JOIN folder_paths fp ON fp.id = i.folder_id WHERE i.id = file_search.rowid),
            ''
          )
          WHERE rowid IN (SELECT id FROM file_items WHERE folder_id IN (SELECT id FROM subtree))
        SQL
        connection.update(sql, "File search")
      end

      def remove(item_id)
        connection.exec_delete("DELETE FROM file_search WHERE rowid = ?", "File search", [ item_id ])
        connection.clear_query_cache
      end

      def rebuild
        connection.execute("DELETE FROM file_search")
        connection.execute("INSERT INTO file_search (rowid, name, folder_path, body) #{METADATA_ROWS}")
        Item.joins(:file_attachment).includes(:folder, file_attachment: :blob).find_each do |item|
          write(item)
        end
      end

      def query(text)
        terms = text.to_s.scan(/"([^"]*)"|(\S+)/).filter_map do |phrase, word|
          if phrase
            words = phrase.scan(/[[:alnum:]]+/)
            %("#{words.join(" ")}") if words.any?
          else
            words = word.scan(/[[:alnum:]]+/)
            %("#{words.join(" ")}"*) if words.any?
          end
        end
        terms.join(" ").presence
      end

      def excerpt_from(raw_snippet)
        return if raw_snippet.blank?
        return unless raw_snippet.include?(SNIPPET_MARK_START)

        cleaned = raw_snippet.delete("#{SNIPPET_MARK_START}#{SNIPPET_MARK_END}")
        ::Event.line(cleaned).presence
      end

      private

      def resolve_item(item_or_id)
        return item_or_id if item_or_id.is_a?(Item)

        Item.includes(:folder, file_attachment: :blob).find_by(id: item_or_id)
      end

      def extract_body(item)
        return "" unless item.file.attached?

        item.preview&.searchable_text(limit: BODY_LIMIT).to_s
      end

      def existing_body_for(item_id)
        sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT body FROM file_search WHERE rowid = ?", item_id ])
        connection.select_value(sql).to_s
      end

      def upsert(item_id, name, folder_path, body)
        remove(item_id)
        connection.exec_insert(
          "INSERT INTO file_search (rowid, name, folder_path, body) VALUES (?, ?, ?, ?)",
          "File search",
          [ item_id, name, folder_path, body ]
        )
        connection.clear_query_cache
      end

      def connection
        ActiveRecord::Base.connection
      end
    end
  end
end
