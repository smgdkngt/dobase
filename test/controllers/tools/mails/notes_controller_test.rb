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

      test "JSON API returns 422 on validation errors and allows status-only notes" do
        post tool_mail_notes_path(@tool, @message), params: { body: "" }, headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_kind_of Array, response.parsed_body["errors"]

        post tool_mail_notes_path(@tool, @message), params: { body: "Note", status: "bogus" }, headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_kind_of Array, response.parsed_body["errors"]

        post tool_mail_notes_path(@tool, @message), params: { body: "", status: "picked_up" }, headers: @headers, as: :json
        assert_response :created
        assert_equal "", response.parsed_body["body"]
        assert_equal "picked_up", response.parsed_body["status"]

        get tool_mail_notes_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        listed = response.parsed_body["notes"].last
        assert_equal "", listed["body"]
        assert_equal "picked_up", listed["status"]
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
        assert_select ".mail-notes-aside .mail-note-body strong", text: "Handled"
        assert_no_match %r{<script>alert\(1\)</script>}, response.body
        assert_select ".mail-list-subject-trail .badge", text: "Waiting on other"
        assert_select "#conversation-#{@message.id}", text: /Handled/, count: 0

        note = @message.notes.last
        delete tool_mail_note_path(@tool, @message, note, folder: "inbox")
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox")
        assert_not ::Mails::Note.exists?(note.id)
      end

      test "javascript links and markdown images in notes are not rendered as links or images" do
        sign_in_as @user

        post tool_mail_notes_path(@tool, @message, folder: "inbox"),
          params: { body: "[click me](javascript:alert(1)) ![tracker](https://evil.example/pixel.png) [safe](https://example.com)" }
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox")

        follow_redirect!
        assert_response :success
        assert_select ".mail-notes-aside .mail-note-body a[href='https://example.com'][target='_blank']", text: "safe"
        assert_select ".mail-notes-aside .mail-note-body a", count: 1
        assert_select ".mail-notes-aside .mail-note-body img", count: 0
        assert_no_match(/javascript:/i, response.body)
      end

      test "deleting a note id from another conversation or another mail tool returns 404" do
        other_message = mails_messages(:inbox_unread)
        other_conv_note = @account.notes.create!(thread_key: other_message.thread_key, user: @user, body: "Other thread")

        delete tool_mail_note_path(@tool, @message, other_conv_note), headers: @headers, as: :json
        assert_response :not_found
        assert ::Mails::Note.exists?(other_conv_note.id)

        other_account = mails_accounts(:other)
        other_tool_note = other_account.notes.create!(thread_key: mails_messages(:other_inbox).thread_key, user: @other, body: "Other tool")

        delete tool_mail_note_path(@tool, @message, other_tool_note), headers: @headers, as: :json
        assert_response :not_found
        assert ::Mails::Note.exists?(other_tool_note.id)
      end

      test "creating a note on a draft is rejected with 422" do
        draft = mails_messages(:draft_message)

        assert_no_difference "::Mails::Note.count" do
          post tool_mail_notes_path(@tool, draft),
            params: { body: "Note on draft", status: "picked_up" },
            headers: @headers, as: :json
        end
        assert_response :unprocessable_entity
        assert_equal [ "Notes can't be added to a draft." ], response.parsed_body["errors"]

        sign_in_as @user
        assert_no_difference "::Mails::Note.count" do
          post tool_mail_notes_path(@tool, draft, folder: "drafts"),
            params: { body: "Note on draft" }
        end
        assert_redirected_to tool_mails_path(@tool, folder: "drafts")
        assert_equal "Notes can't be added to a draft.", flash[:alert]
      end

      test "status none clears conversation status in JSON and HTML" do
        post tool_mail_notes_path(@tool, @message),
          params: { body: "Picked up", status: "picked_up" },
          headers: @headers, as: :json
        assert_response :created

        post tool_mail_notes_path(@tool, @message),
          params: { body: "Back to triage", status: "none" },
          headers: @headers, as: :json
        assert_response :created
        assert_equal "none", response.parsed_body["status"]

        get tool_mail_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_nil response.parsed_body["status"]
        assert_equal false, response.parsed_body["status_stale"]

        get tool_mails_path(@tool), headers: @headers, as: :json
        assert_response :success
        conv = response.parsed_body["conversations"].find { |c| c["thread_id"] == @message.thread_id }
        assert_nil conv["status"]
        assert_equal false, conv["status_stale"]

        get tool_mail_notes_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_nil response.parsed_body["status"]
        assert_equal false, response.parsed_body["status_stale"]

        sign_in_as @user
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success
        assert_select ".mail-reading-head .badge", count: 0
        assert_select ".mail-notes-aside .mail-status-segment-btn.is-active", count: 0
        assert_select ".mail-notes-aside .mail-status-clear", count: 0
        assert_select ".mail-note .badge", text: "Status cleared"
      end

      test "stale status is exposed in JSON index/show/notes and rendered dimmed with new reply hint in HTML" do
        @account.notes.create!(
          thread_key: @message.thread_key,
          user: @user,
          body: "Waiting on reports",
          status: "waiting_on_other",
          created_at: 30.minutes.ago
        )

        # Fresh before any newer incoming reply
        get tool_mail_path(@tool, @message), headers: @headers, as: :json
        assert_equal false, response.parsed_body["status_stale"]

        # New incoming reply arrives after the status note
        @account.messages.create!(
          message_id: "<newer-reply@example.com>",
          thread_id: @message.thread_id,
          folder: "INBOX",
          from_address: "reports@example.com",
          from_name: "Reports Bot",
          subject: "Re: Your weekly report",
          body_plain: "Here is the update.",
          sent_at: 5.minutes.ago
        )

        get tool_mails_path(@tool), headers: @headers, as: :json
        assert_response :success
        conv = response.parsed_body["conversations"].find { |c| c["thread_id"] == @message.thread_id }
        assert_equal "waiting_on_other", conv["status"]
        assert_equal true, conv["status_stale"]

        get tool_mail_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_equal "waiting_on_other", response.parsed_body["status"]
        assert_equal true, response.parsed_body["status_stale"]

        get tool_mail_notes_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_equal true, response.parsed_body["status_stale"]

        sign_in_as @user
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success
        assert_select ".mail-list-subject-trail .mail-note-status.is-stale .badge.badge-muted", text: "Waiting on other"
        assert_select ".mail-list-subject-trail .mail-note-stale-hint", text: "· new reply"
        assert_select ".mail-reading-title-row > .mail-note-status", count: 0
        assert_select ".mail-reading-head .mail-reading-status-narrow .mail-note-status.is-stale .badge.badge-muted", text: "Waiting on other"
        assert_select ".mail-notes-aside .mail-notes-drawer-toggle .mail-note-status.is-stale .badge.badge-muted", text: "Waiting on other"
        assert_select ".mail-notes-aside .mail-notes-aside-status .mail-note-stale-hint", text: "· new reply"
        assert_select ".mail-notes-aside .mail-status-segment-btn--waiting_on_other.is-active.is-stale[aria-pressed='true']:not([disabled])"
      end

      test "synced IMAP status is never stale and does not override a note with status none" do
        @account.thread_statuses.find_or_initialize_by(thread_key: @message.thread_key).update!(status: "waiting_on_us")

        # Even with a newer incoming reply, a synced IMAP status is not stale
        @account.messages.create!(
          message_id: "<synced-newer-reply@example.com>",
          thread_id: @message.thread_id,
          folder: "INBOX",
          from_address: "reports@example.com",
          subject: "Re: Your weekly report",
          sent_at: 1.minute.from_now
        )

        get tool_mails_path(@tool), headers: @headers, as: :json
        assert_response :success
        conv = response.parsed_body["conversations"].find { |c| c["thread_id"] == @message.thread_id }
        assert_equal "waiting_on_us", conv["status"]
        assert_equal false, conv["status_stale"]
        assert_equal [], conv["labels"]

        get tool_mail_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_equal "waiting_on_us", response.parsed_body["status"]
        assert_equal false, response.parsed_body["status_stale"]
        assert_equal [], response.parsed_body["labels"]

        get tool_mail_notes_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_equal "waiting_on_us", response.parsed_body["status"]
        assert_equal false, response.parsed_body["status_stale"]

        # Adding a note with status "none" clears status and prevents fallback even if a ThreadStatus row exists
        post tool_mail_notes_path(@tool, @message),
          params: { body: "Clearing synced status", status: "none" },
          headers: @headers, as: :json
        assert_response :created

        @account.thread_statuses.find_or_initialize_by(thread_key: @message.thread_key).update!(status: "waiting_on_us")

        get tool_mails_path(@tool), headers: @headers, as: :json
        conv = response.parsed_body["conversations"].find { |c| c["thread_id"] == @message.thread_id }
        assert_nil conv["status"]
        assert_equal false, conv["status_stale"]

        get tool_mail_path(@tool, @message), headers: @headers, as: :json
        assert_nil response.parsed_body["status"]
        assert_equal false, response.parsed_body["status_stale"]

        get tool_mail_notes_path(@tool, @message), headers: @headers, as: :json
        assert_nil response.parsed_body["status"]
        assert_equal false, response.parsed_body["status_stale"]
      end

      test "notes_panel setting hides the notes aside when off while keeping status, labels, and API" do
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Internal context", status: "picked_up")
        @account.add_label(@message, "Urgent")
        sign_in_as @user

        # Default: notes_panel is enabled
        assert @account.notes_panel?
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success
        assert_select "aside.mail-notes-aside"
        assert_select ".mail-notes-aside .mail-note-body", text: /Internal context/
        assert_select ".mail-notes-aside .mail-status-segment-btn--picked_up.is-active[aria-pressed='true'][disabled]"
        assert_select ".mail-notes-aside .mail-status-segment-btn--done:not([disabled])"
        assert_select ".mail-list-status-picker", count: 0
        assert_select ".mail-reading-title-row > .badge", count: 0
        assert_select ".mail-reading-title-row .mail-reading-status-narrow .badge", text: "Picked up"
        assert_select ".mail-notes-open-btn .mail-notes-open-count", text: "1"
        assert_select ".mail-reading-labels a.mail-label-chip", text: /Urgent/
        assert_select "#conversation-#{@message.id} .mail-list-subject-trail .badge", text: "Picked up"
        assert_select "#conversation-#{@message.id} .mail-list-note a.mail-label-list-chip", text: /Urgent/
        assert_select "#conversation-#{@message.id}", text: /Internal context/, count: 0

        # Disabled: no notes panel, header status picker lets user change/clear status, labels stay
        @account.update!(notes_panel: false)
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success
        assert_select "aside.mail-notes-aside", count: 0
        assert_select ".mail-notes-open-btn", count: 0
        assert_select ".mail-reading-status-narrow", count: 0
        assert_select ".mail-list-status-picker button.mail-board-status-trigger[commandfor='mail-status-menu-#{@tool.id}']", text: /Picked up/
        assert_select "#mail-status-menu-#{@tool.id} button[name='status'][value='picked_up'][aria-current='true'][disabled]"
        assert_select "#mail-status-menu-#{@tool.id} button[name='status'][value='waiting_on_us']:not([disabled])"
        assert_select "#mail-status-menu-#{@tool.id} button[name='status'][value='waiting_on_other']:not([disabled])"
        assert_select "#mail-status-menu-#{@tool.id} button[name='status'][value='done']:not([disabled])"
        assert_select "#mail-status-menu-#{@tool.id} button[name='status'][value='none']", text: "Clear"
        assert_select ".mail-reading-title-row .badge", text: "Picked up"
        assert_select ".mail-reading-labels a.mail-label-chip", text: /Urgent/
        assert_select "#conversation-#{@message.id} .mail-list-subject-trail .badge", text: "Picked up"
        assert_select "#conversation-#{@message.id} .mail-list-note a.mail-label-list-chip", text: /Urgent/
        assert_select "#conversation-#{@message.id}", text: /Internal context/, count: 0

        # Notes remain accessible via JSON API even with notes_panel off
        get tool_mail_notes_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_equal "picked_up", response.parsed_body["status"]
        assert_equal [ "Internal context" ], response.parsed_body["notes"].map { |n| n["body"] }

        # Changing and clearing status via the header picker endpoint
        post tool_mail_notes_path(@tool, @message, folder: "inbox"), params: { body: "", status: "waiting_on_us" }
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox")
        follow_redirect!
        assert_select ".mail-list-status-picker button.mail-board-status-trigger", text: /Waiting on us/
        assert_select ".mail-reading-title-row .badge", text: "Waiting on us"

        post tool_mail_notes_path(@tool, @message, folder: "inbox"), params: { body: "", status: "none" }
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox")
        follow_redirect!
        assert_select ".mail-list-status-picker button.mail-board-status-trigger", text: /Status/
        assert_select "#mail-status-menu-#{@tool.id} button[name='status'][value='none']", count: 0
        assert_select ".mail-reading-title-row .badge", count: 0
        assert_select "#conversation-#{@message.id} .mail-list-subject-trail .badge", count: 0
      end

      test "drawer actions keep the notes drawer open across redirects and preserve tab" do
        sign_in_as @user

        # Default view renders the drawer/sheet closed
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success
        assert_select "aside.mail-notes-aside[popover='auto'][data-collapse-open-value='false'][data-mail-notes-sheet-open-value='false']"
        assert_select ".mail-notes-drawer-toggle[aria-expanded='false']"
        assert_select ".mail-notes-aside-body.hidden"
        assert_select ".mail-notes-aside-form[action*='notes=open']"

        # Creating a note with notes=open redirects with notes=open and tab preserved
        post tool_mail_notes_path(@tool, @message, folder: "inbox", notes: "open", tab: "waiting_on_us"),
          params: { body: "Drawer note", status: "picked_up" }
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox", tab: "waiting_on_us", notes: "open")

        follow_redirect!
        assert_response :success
        assert_select "aside.mail-notes-aside[popover='auto'][data-collapse-open-value='true'][data-mail-notes-sheet-open-value='true']"
        assert_select ".mail-notes-drawer-toggle[aria-expanded='true']"
        assert_select ".mail-notes-aside-body:not(.hidden)"
        assert_select ".mail-notes-drawer-title", text: "Notes (1)"
        assert_select ".mail-notes-open-btn .mail-notes-open-count", text: "1"

        # Deleting a note with notes=open also preserves notes=open and tab
        note = @message.notes.last
        delete tool_mail_note_path(@tool, @message, note, folder: "inbox", notes: "open", tab: "waiting_on_us")
        assert_redirected_to tool_mail_path(@tool, @message, folder: "inbox", tab: "waiting_on_us", notes: "open")

        # From board, notes=open and tab/column are preserved and render the board drawer/sheet open
        post tool_mail_notes_path(@tool, @message, folder: "inbox", from: "board", column: "picked_up", tab: "picked_up", notes: "open"),
          params: { body: "", status: "waiting_on_us" }
        assert_redirected_to tool_mails_board_path(@tool, open: @message.id, folder: "inbox", column: "picked_up", tab: "picked_up", notes: "open")

        follow_redirect!
        assert_response :success
        assert_select "aside.mail-notes-aside[popover='auto'][data-collapse-open-value='true'][data-mail-notes-sheet-open-value='true']"
        assert_select ".mail-notes-drawer-toggle[aria-expanded='true']"
        assert_select ".mail-notes-aside-body:not(.hidden)"
      end

      test "notes timeline shows agent avatar and posted_by and avoids duplicate author on status-only notes" do
        agent_note = @account.notes.create!(
          thread_key: @message.thread_key,
          user: @user,
          body: "Triaged by agent",
          status: "picked_up",
          via: "Claude",
          agent: true
        )
        status_note = @account.notes.create!(
          thread_key: @message.thread_key,
          user: @user,
          body: "",
          status: "waiting_on_us"
        )
        sign_in_as @user

        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success

        assert_select "#mails_note_#{agent_note.id} .avatar [role='img'][aria-label='Agent']"
        assert_select "#mails_note_#{agent_note.id} .mail-notes-timeline-author", text: /Claude\s+for #{@user.first_name}/

        assert_select "#mails_note_#{status_note.id} .avatar"
        assert_select "#mails_note_#{status_note.id} .mail-notes-timeline-author", count: 0
        assert_select "#mails_note_#{status_note.id} .mail-notes-timeline-status-only", text: /#{Regexp.escape(@user.name)} set the status to Waiting on us/

        assert_select ".mail-notes-drawer-title", text: "Notes (2)"
      end

      test "account settings form renders and saves notes_panel" do
        sign_in_as @user
        assert @account.notes_panel?

        get edit_tool_path(@tool, tab: "email")
        assert_response :success
        assert_select "input[type=checkbox][name='mails_account[notes_panel]'][checked]"

        patch tool_mails_account_path(@tool), params: { mails_account: { notes_panel: "0" } }
        assert_redirected_to tool_mails_path(@tool)
        assert_not @account.reload.notes_panel?

        patch tool_mails_account_path(@tool), params: { mails_account: { notes_panel: "1" } }
        assert_redirected_to tool_mails_path(@tool)
        assert @account.reload.notes_panel?
      end

      test "notes button aria-label includes count, topbar badge uses locale digits, and reply all avoids redundant title" do
        mails_messages(:sent_message).update!(to_addresses: [ "reports@example.com", "team@example.com" ].to_json)
        sign_in_as @user

        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success
        assert_select ".mail-notes-open-btn[aria-label='Notes']"
        assert_select ".mail-reply-all[aria-label='Reply All']"
        assert_select ".mail-reply-all[title]", count: 0
        assert_select "textarea.mail-note-textarea[data-mail-notes-sheet-target='input'][data-action='input->mail-notes-sheet#syncBusy']"

        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "First")
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_select ".mail-notes-open-btn[aria-label='1 note']"

        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Second")
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_select ".mail-notes-open-btn[aria-label='2 notes']"

        @user.update!(locale: "fa")
        get tool_mail_path(@tool, @message, folder: "inbox")
        assert_response :success
        assert_select ".mail-notes-open-btn[aria-label='۲ یادداشت']"
        assert_select ".mail-folder-picker-button .mail-folder-count", text: "۱"
      end
    end
  end
end
