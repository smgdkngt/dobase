# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class NotesControllerTest < ActionDispatch::IntegrationTest
      setup do
        @user = users(:one)
        @other = users(:two)
        @tool = tools(:my_mail)
        @account = mails_accounts(:primary)
        @message = mails_messages(:inbox_read)
        @headers = api_headers(@user, name: "Claude", agent: true)
      end

      test "JSON API creates, lists and deletes notes and exposes them on mail show and index" do
        post tool_mail_notes_path(@tool, @message),
          params: { body: "Picked up by Eilers · fix in review", status: "picked_up" },
          headers: @headers, as: :json

        assert_response :created
        created = response.parsed_body
        assert_equal "Picked up by Eilers · fix in review", created["body"]
        assert_equal "picked_up", created["status"]
        assert_equal "Claude", created["via"]
        assert_equal true, created["agent"]
        assert_equal "Claude for #{@user.first_name}", created["by"]
        assert_equal @user.id, created.dig("user", "id")

        # Add a second note without status: conversation status remains picked_up
        post tool_mail_notes_path(@tool, @message),
          params: { body: "Waiting on CI run\nDetails on line 2" },
          headers: @headers, as: :json
        assert_response :created
        second = response.parsed_body
        assert_nil second["status"]

        # GET /notes
        get tool_mail_notes_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        listing = response.parsed_body
        assert_equal @message.id, listing["mail_id"]
        assert_equal @message.thread_key, listing["thread_key"]
        assert_equal "picked_up", listing["status"]
        assert_equal [ created["id"], second["id"] ], listing["notes"].map { |n| n["id"] }

        # Mail show JSON includes status and notes
        get tool_mail_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        shown = response.parsed_body
        assert_equal "picked_up", shown["status"]
        assert_equal [ created["id"], second["id"] ], shown["notes"].map { |n| n["id"] }

        # Mail index JSON includes status and latest_note per conversation
        get tool_mails_path(@tool), headers: @headers, as: :json
        assert_response :success
        conv = response.parsed_body["conversations"].find { |c| c["thread_id"] == @message.thread_id }
        assert_equal "picked_up", conv["status"]
        assert_equal second["id"], conv.dig("latest_note", "id")
        assert_equal "Waiting on CI run", conv.dig("latest_note", "text")
        assert_equal "Claude for #{@user.first_name}", conv.dig("latest_note", "by")
        assert conv.dig("latest_note", "created_at").present?

        other_conv = response.parsed_body["conversations"].find { |c| c["thread_id"] == mails_messages(:inbox_unread).thread_id }
        assert_nil other_conv["status"]
        assert_nil other_conv["latest_note"]

        # DELETE /notes/:id
        delete tool_mail_note_path(@tool, @message, second["id"]), headers: @headers, as: :json
        assert_response :no_content
        assert_not ::Mails::Note.exists?(second["id"])
      end

      test "JSON API returns 422 on validation errors" do
        post tool_mail_notes_path(@tool, @message), params: { body: "" }, headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_kind_of Array, response.parsed_body["errors"]

        post tool_mail_notes_path(@tool, @message), params: { body: "Note", status: "bogus" }, headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_kind_of Array, response.parsed_body["errors"]
      end

      test "read-only token can list notes but cannot create or delete them" do
        note = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Existing", status: "waiting_on_us")
        read_headers = api_headers(@user, permission: "read")

        get tool_mail_notes_path(@tool, @message), headers: read_headers, as: :json
        assert_response :success
        assert_equal [ note.id ], response.parsed_body["notes"].map { |n| n["id"] }

        post tool_mail_notes_path(@tool, @message), params: { body: "Blocked" }, headers: read_headers, as: :json
        assert_response :forbidden

        delete tool_mail_note_path(@tool, @message, note), headers: read_headers, as: :json
        assert_response :forbidden
        assert ::Mails::Note.exists?(note.id)
      end

      test "user without tool access is forbidden" do
        other_headers = api_headers(@other)

        get tool_mail_notes_path(@tool, @message), headers: other_headers, as: :json
        assert_response :forbidden

        post tool_mail_notes_path(@tool, @message), params: { body: "No access" }, headers: other_headers, as: :json
        assert_response :forbidden
      end

      test "collaborator can delete own note, cannot delete another's note, owner can delete any note" do
        @tool.collaborators.create!(user: @other, role: "collaborator")
        owners_note = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Owner note")
        collab_note = @account.notes.create!(thread_key: @message.thread_key, user: @other, body: "Collab note")

        # Collaborator cannot delete owner's note
        delete tool_mail_note_path(@tool, @message, owners_note), headers: api_headers(@other), as: :json
        assert_response :forbidden
        assert ::Mails::Note.exists?(owners_note.id)

        # Owner can delete collaborator's note
        delete tool_mail_note_path(@tool, @message, collab_note), headers: @headers, as: :json
        assert_response :no_content
        assert_not ::Mails::Note.exists?(collab_note.id)

        # Collaborator can delete their own note
        own_note = @account.notes.create!(thread_key: @message.thread_key, user: @other, body: "My own note")
        delete tool_mail_note_path(@tool, @message, own_note), headers: api_headers(@other), as: :json
        assert_response :no_content
        assert_not ::Mails::Note.exists?(own_note.id)
      end

      test "HTML flow creates and deletes notes and escapes raw HTML in markdown" do
        sign_in_as @user

        post tool_mail_notes_path(@tool, @message, folder: "inbox"),
          params: { body: "**Handled** <script>alert(1)</script>", status: "waiting_on_other" }
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox")

        follow_redirect!
        assert_response :success
        assert_select ".mail-notes .mail-note-body strong", text: "Handled"
        assert_no_match %r{<script>alert\(1\)</script>}, response.body
        assert_select ".mail-list-note .badge", text: "Waiting on other"

        note = @message.notes.last
        delete tool_mail_note_path(@tool, @message, note, folder: "inbox")
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox")
        assert_not ::Mails::Note.exists?(note.id)
      end
    end
  end
end
