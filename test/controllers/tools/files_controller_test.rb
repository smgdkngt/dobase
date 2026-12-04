# frozen_string_literal: true

require "test_helper"

module Tools
  class FilesControllerTest < ActionDispatch::IntegrationTest
    include ActiveJob::TestHelper

    setup do
      sign_in_as users(:one)
      @tool = tools(:my_files)
    end

    test "show renders files page with folders and files" do
      get tool_files_path(@tool)
      assert_response :success
      assert_includes response.body, "Documents"
      assert_includes response.body, "Photos"
      assert_includes response.body, "readme.txt"
    end

    test "show with folder_id renders subfolder contents" do
      get tool_files_path(@tool, folder_id: file_folders(:documents).id)
      assert_response :success
      assert_includes response.body, "report.pdf"
      assert_includes response.body, "Subfolder"
    end

    test "show with list view mode" do
      get tool_files_path(@tool, view: "list")
      assert_response :success
      assert_includes response.body, "readme.txt"
    end

    test "requires authentication" do
      sign_out
      get tool_files_path(@tool)
      assert_redirected_to new_session_path
    end

    test "show runs the same number of queries however many files and shares the folder has" do
      add_files = -> do
        4.times do
          name = "#{SecureRandom.hex(4)}.txt"
          item = @tool.file_items.create!(name: name, file: { io: StringIO.new("text"), filename: name, content_type: "text/plain" })
          ::Files::Share.create!(shareable: item, created_by: users(:one))
        end
        folder = @tool.file_folders.create!(name: "Shared #{SecureRandom.hex(4)}")
        ::Files::Share.create!(shareable: folder, created_by: users(:one))
      end

      assert_queries_independent_of(add_files) { get tool_files_path(@tool) }
    end

    test "show renders context menu items with Copy link and Move to and the move folder tree" do
      get tool_files_path(@tool)

      assert_response :success
      assert_select "template[data-context-menu-items]"
      assert_includes response.body, "Copy link"
      assert_includes response.body, "Move to…"
      assert_select "dialog[data-files-target='moveDialog'] label[data-files-target='moveOption'][data-folder-id='#{file_folders(:nested_folder).id}']"
      assert_select "dialog[data-files-target='shareDialog'] turbo-frame#share-content-#{@tool.id}"
    end

    test "show inside a subfolder renders breadcrumbs using the shared nav" do
      get tool_files_path(@tool, folder_id: file_folders(:nested_folder).id)

      assert_response :success
      assert_select "nav[aria-label='Breadcrumb'] a[href='#{tool_files_path(@tool)}']"
      assert_select "nav[aria-label='Breadcrumb'] a[href='#{tool_files_path(@tool, folder_id: file_folders(:documents).id)}']", text: "Documents"
      assert_select "nav[aria-label='Breadcrumb'] span[aria-current='page']", text: "Subfolder"
    end

    test "show searches across folders by file content and displays folder path and excerpt" do
      acme = @tool.file_folders.create!(name: "Acme")
      perform_enqueued_jobs do
        @tool.file_items.create!(name: "overleg.md", folder: acme,
          file: { io: StringIO.new("Discussed the platypus migration plan."), filename: "overleg.md", content_type: "text/markdown" })
      end

      get tool_files_path(@tool, q: "platypus")

      assert_response :success
      assert_select "form.search-form input[name='q'][value='platypus']"
      assert_includes response.body, "overleg.md"
      assert_includes response.body, "Acme"
      assert_includes response.body, "migration plan"
    end

    test "show sorts files by name, size, and date and renders sortable headers in list view" do
      @tool.file_items.create!(name: "alpha.txt", file_size: 100, created_at: 3.days.ago)
      @tool.file_items.create!(name: "zeta.txt", file_size: 9000, created_at: 1.day.ago)

      get tool_files_path(@tool, view: "list", sort: "size", dir: "desc")
      assert_response :success
      assert_select ".files-list-header a[aria-current='true']", text: "Size"
      assert_operator response.body.index("zeta.txt"), :<, response.body.index("alpha.txt")
      assert_equal "size", response.cookies["files_sort"]
      assert_equal "desc", response.cookies["files_dir"]

      get tool_files_path(@tool, view: "list", sort: "name", dir: "asc")
      assert_response :success
      assert_operator response.body.index("alpha.txt"), :<, response.body.index("zeta.txt")
    end
  end
end
