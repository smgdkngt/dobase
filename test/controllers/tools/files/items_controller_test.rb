# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    class ItemsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_files)
      end

      test "a file's page lets it be zoomed in on, as the viewer does" do
        picture = @tool.file_items.create!(name: "sample.png", file: { io: file_fixture("sample.png").open, filename: "sample.png", content_type: "image/png" })
        notes = @tool.file_items.create!(name: "notes.txt", file: { io: StringIO.new("Remember the milk"), filename: "notes.txt", content_type: "text/plain" })

        get tool_files_item_path(@tool, picture)
        assert_response :success
        assert_select ".zoom-stage[data-controller='zoom'] [data-zoom-target='scroller'] img[data-zoom-target='picture']"
        assert_select ".zoom-stage .zoom-controls button", 3

        get tool_files_item_path(@tool, notes)
        assert_select ".zoom-stage .file-text-preview[data-zoom-target='scroller'] pre", "Remember the milk"
        assert_select "[data-zoom-target='scroller']", 1
      end

      test "update moves a file into a folder of the same tool" do
        file = file_items(:readme)

        patch tool_files_item_path(@tool, file), params: { file: { folder_id: file_folders(:photos).id } }, as: :json

        assert_response :success
        assert_equal file_folders(:photos), file.reload.folder
      end

      test "a file can't be moved into a folder of another tool" do
        other_tool = Tool.create!(name: "Other Files", tool_type: tool_types(:files), owner: users(:two))
        foreign_folder = other_tool.file_folders.create!(name: "Theirs")
        file = file_items(:readme)

        patch tool_files_item_path(@tool, file), params: { file: { folder_id: foreign_folder.id } }, as: :json

        assert_nil file.reload.folder_id
        assert_empty foreign_folder.files
      end

      test "show uses tool_topbar, puts Details in a popover, and links to previous and next siblings" do
        first = @tool.file_items.create!(name: "01-first.md", file: { io: StringIO.new("# Intro\n\n## Details\n\nBody"), filename: "01-first.md", content_type: "text/markdown" })
        middle = @tool.file_items.create!(name: "02-middle.md", file: { io: StringIO.new("# Heading One\n\n## Heading Two\n\nBody"), filename: "02-middle.md", content_type: "text/markdown" })
        last = @tool.file_items.create!(name: "03-last.md", file: { io: StringIO.new("End"), filename: "03-last.md", content_type: "text/plain" })

        get tool_files_item_path(@tool, middle)

        assert_response :success
        assert_select ".tool-topbar"
        assert_select ".file-page-header", 0
        assert_select "button[aria-label='Details'][popovertarget='file-details-#{@tool.id}-#{middle.id}']"
        assert_select "#file-details-#{@tool.id}-#{middle.id}[popover='auto']"
        assert_select "a[href='#{tool_files_item_path(@tool, first)}']"
        assert_select "a[href='#{tool_files_item_path(@tool, last)}']"
        assert_select "[data-controller*='document-toc']"
        assert_select ".markdown-preview[data-document-toc-target='content']"
        assert_select "aside.file-toc-rail[data-document-toc-target='rail']"
      end

      test "show renders the first part of a large text file with a download link" do
        large = @tool.file_items.create!(name: "transcript.txt",
          file: { io: StringIO.new("Opening line\n" + ("x" * (FilePreview::MAX_TEXT_BYTES + 100))), filename: "transcript.txt", content_type: "text/plain" })

        get tool_files_item_path(@tool, large)

        assert_response :success
        assert_select ".file-text-preview pre", /Opening line/
        assert_select ".file-preview-truncated-note a[href='#{tool_files_item_download_path(@tool, large)}']", text: "Download for all of it"
      end
    end
  end
end
