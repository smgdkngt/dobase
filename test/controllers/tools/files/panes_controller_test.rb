# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    class PanesControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_files)
      end

      test "a file's pane shows the file with who added it" do
        file = @tool.file_items.create!(name: "list.csv", created_by: users(:one),
          file: { io: StringIO.new("Task,Owner\nShip it,Sem\n"), filename: "list.csv", content_type: "text/csv" })

        get tool_files_pane_path(@tool, file_id: file.id), headers: { "Turbo-Frame" => "files_pane_#{@tool.id}" }

        assert_response :success
        assert_select "turbo-frame#files_pane_#{@tool.id}" do
          assert_select "h2", text: "list.csv"
          assert_select ".files-pane-meta", text: /#{users(:one).name}/
          assert_select "table td", text: "Ship it"
        end
      end

      test "a folder's pane lists what is in it" do
        folder = file_folders(:documents)

        get tool_files_pane_path(@tool, folder_id: folder.id)

        assert_response :success
        assert_select "h2", text: folder.name
        assert_select ".files-pane-entry", text: /report\.pdf/
      end

      test "a file of another tool is not shown" do
        other = Tool.create!(name: "Elsewhere", tool_type: ToolType.find_by!(slug: "files"), owner: users(:two))
        file = other.file_items.create!(name: "secret.txt", file: { io: StringIO.new("x"), filename: "secret.txt", content_type: "text/plain" })

        get tool_files_pane_path(@tool, file_id: file.id), headers: api_headers(users(:one), permission: "read")

        assert_response :not_found
      end

      test "a token gets the pane as JSON" do
        get tool_files_pane_path(@tool, folder_id: file_folders(:documents).id), headers: api_headers(users(:one), permission: "read")

        assert_response :success
        body = response.parsed_body
        assert_equal file_folders(:documents).name, body.dig("folder", "name")
        assert(body["files"].any? { |file| file["name"] == "report.pdf" })
      end
    end
  end
end
