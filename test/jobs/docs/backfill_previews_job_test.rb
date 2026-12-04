# frozen_string_literal: true

require "test_helper"

module Docs
  class BackfillPreviewsJobTest < ActiveSupport::TestCase
    test "fills preview, preview_html, search columns, and word_count in batches without touching timestamps" do
      tool = tools(:my_docs)
      with_body = tool.documents.create!(
        title: "Überblick",
        content: %(<p>Q&amp;A and <a href="https://example.com">link</a></p>)
      )
      without_body = tool.documents.create!(title: "Empty Note")

      past = 2.days.ago.change(usec: 0)
      with_body.update_columns(preview: nil, preview_html: nil, search_title: nil, search_text: nil, word_count: 0, updated_at: past, last_edited_at: past)
      without_body.update_columns(preview: nil, preview_html: nil, search_title: nil, search_text: nil, word_count: 0, updated_at: past, last_edited_at: past)

      Docs::BackfillPreviewsJob.perform_now(batch_size: 1)

      with_body.reload
      assert_equal "Q&A and link", with_body[:preview]
      assert_includes with_body[:preview_html], "<span>link</span>"
      assert_not_includes with_body[:preview_html], "<a "
      assert_equal "überblick", with_body[:search_title]
      assert_equal "q&a and link", with_body[:search_text]
      assert_equal 3, with_body.word_count
      assert_equal past, with_body.updated_at
      assert_equal past, with_body.last_edited_at

      without_body.reload
      assert_equal "", without_body[:preview]
      assert_equal "", without_body[:preview_html]
      assert_equal "empty note", without_body[:search_title]
      assert_equal "", without_body[:search_text]
      assert_equal 0, without_body.word_count
    end

    test "skips already filled documents and is idempotent" do
      doc = tools(:my_docs).documents.create!(title: "Filled", content: "<p>Body</p>")
      doc.update_columns(preview: "custom preview", preview_html: "<p>custom</p>", search_title: "filled", search_text: "body")

      Docs::BackfillPreviewsJob.perform_now

      assert_equal "custom preview", doc.reload[:preview]
      assert_equal "<p>custom</p>", doc[:preview_html]

      # Running again once every document is filled executes no updates
      assert_nothing_raised { Docs::BackfillPreviewsJob.perform_now }
    end
  end
end
