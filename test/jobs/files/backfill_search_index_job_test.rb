# frozen_string_literal: true

require "test_helper"

module Files
  class BackfillSearchIndexJobTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    setup do
      @tool = tools(:my_files)
      @folder = file_folders(:documents)
    end

    test "indexes attached searchable items with an empty body or missing index row in batches" do
      empty_body_item = @tool.file_items.create!(
        name: "notes.txt",
        folder: @folder,
        file: { io: StringIO.new("Discussed ocelot schedule"), filename: "notes.txt", content_type: "text/plain" }
      )
      missing_row_item = @tool.file_items.create!(
        name: "plan.md",
        file: { io: StringIO.new("Prepared capybara roadmap"), filename: "plan.md", content_type: "text/markdown" }
      )
      binary_item = @tool.file_items.create!(
        name: "sample.png",
        file: { io: StringIO.new(file_fixture("sample.png").binread), filename: "sample.png", content_type: "image/png" }
      )
      unattached_item = @tool.file_items.create!(name: "placeholder.txt")

      # Simulate existing rows created by the migration (empty body) or missing altogether
      Files::SearchIndex.write_metadata(empty_body_item, body: "")
      Files::SearchIndex.remove(missing_row_item.id)
      Files::SearchIndex.remove(unattached_item.id)

      past = 2.days.ago.change(usec: 0)
      empty_body_item.update_columns(updated_at: past)
      missing_row_item.update_columns(updated_at: past)

      assert_empty @tool.file_items.active.search("ocelot").to_a
      assert_empty @tool.file_items.active.search("capybara").to_a

      Files::BackfillSearchIndexJob.perform_now(batch_size: 1)

      found = @tool.file_items.active.search("Documents ocelot").sole
      assert_equal empty_body_item.id, found.id
      assert_equal [ missing_row_item ], @tool.file_items.active.search("capybara").to_a
      assert_equal past, empty_body_item.reload.updated_at
      assert_equal past, missing_row_item.reload.updated_at

      # Non-searchable binary and unattached items stay untouched
      assert_equal "", indexed_body(binary_item.id)
      assert_nil indexed_body(unattached_item.id)
    end

    test "skips rows already indexed and is idempotent" do
      indexed = @tool.file_items.create!(
        name: "done.txt",
        file: { io: StringIO.new("Original text"), filename: "done.txt", content_type: "text/plain" }
      )
      Files::SearchIndex.write_metadata(indexed, body: "custom indexed body")

      Files::BackfillSearchIndexJob.perform_now

      assert_equal "custom indexed body", indexed_body(indexed.id)

      # Running again does no writes once searchable rows have a body
      assert_nothing_raised { Files::BackfillSearchIndexJob.perform_now }
      assert_equal "custom indexed body", indexed_body(indexed.id)
    end

    private

    def indexed_body(item_id)
      sql = ActiveRecord::Base.sanitize_sql_array([ "SELECT body FROM file_search WHERE rowid = ?", item_id ])
      ActiveRecord::Base.connection.select_value(sql)
    end
  end
end
