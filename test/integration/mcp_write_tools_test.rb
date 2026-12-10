# frozen_string_literal: true

require "test_helper"

# Every tool that changes something, through /mcp, with a token that may write.
class McpWriteToolsTest < ActionDispatch::IntegrationTest
  class FakeSmtp
    attr_reader :sent

    def initialize
      @sent = []
    end

    def send_email(**email)
      @sent << email
      true
    end
  end

  setup do
    @user = users(:one)
    @access_token = @user.access_tokens.create!(name: "Claude", permission: "write", agent: true)
    @token = @access_token.token
    @session = mcp_session(@token)
  end

  test "every tool that writes is tried in this file" do
    source = File.read(__FILE__)
    untried = Mcp::Tools.all.values.reject(&:read_only?).map(&:name).reject { source.include?(%("#{it}")) }
    assert_empty untried
  end

  test "a destructive tool does nothing without confirm, and says what to do" do
    card = cards(:first_task)
    message = call("card_delete", tool_id: tools(:project_board).id, card_id: card.id, confirm: false)
    assert_includes message, "confirm: true"
    assert Boards::Card.exists?(card.id)
  end

  test "a read-only connection can't write" do
    @access_token.update!(permission: "read")
    message = call("card_create", tool_id: tools(:project_board).id, title: "No")
    assert_includes message, "read-only"
    assert_equal "denied", Mcp::ToolCall.last.outcome
  end

  test "boards" do
    board = tools(:project_board)
    columns = board.board.columns.order(:position)

    card = call!("card_create", tool_id: board.id, title: "From Claude", description: "Line one\n\nSee https://example.com.",
      due: "tomorrow", assignee: "me", color: "green", column: columns.second.name)
    record = Boards::Card.find(card["id"])
    assert_equal columns.second, record.column
    assert_equal Date.tomorrow, record.due_date
    assert_equal @user, record.assigned_user
    assert_includes record.description.body.to_html, %(<a href="https://example.com">https://example.com</a>)

    call!("card_update", tool_id: board.id, card_id: record.id, title: "Renamed", due: "none", color: "none")
    assert_equal [ "Renamed", nil ], record.reload.then { [ it.title, it.due_date ] }

    moved = call!("card_move", tool_id: board.id, card_id: record.id, column: columns.first.id.to_s, position: 1)
    assert_equal [ columns.first.id, 0 ], [ record.reload.column_id, moved["position"] ]

    call!("card_archive", tool_id: board.id, card_id: record.id)
    assert record.reload.archived_at
    call!("card_unarchive", tool_id: board.id, card_id: record.id)
    assert_nil record.reload.archived_at

    comment = call!("card_comment", tool_id: board.id, card_id: record.id, text: "On it")
    assert_equal "Claude", record.comments.find(comment["id"]).via
    edited = call!("card_edit_comment", tool_id: board.id, card_id: record.id, comment_id: comment["id"], text: "On it now")
    assert_equal "On it now", edited["body"]
    assert_not_nil edited["edited_at"]
    call!("card_uncomment", tool_id: board.id, card_id: record.id, comment_id: comment["id"], confirm: true)
    assert_empty record.comments.reload

    attached = call!("card_attach", tool_id: board.id, card_id: record.id, files: [ base64_file("notes.txt", "hello") ])
    assert_equal [ "notes.txt" ], attached["items"].pluck("filename")
    call!("card_detach", tool_id: board.id, card_id: record.id, attachment_id: attached["items"].first["id"], confirm: true)
    assert_empty record.attachments.reload

    call!("card_delete", tool_id: board.id, card_id: record.id, confirm: true)
    assert_not Boards::Card.exists?(record.id)

    column = call!("column_create", tool_id: board.id, name: "Later")
    call!("column_rename", tool_id: board.id, column_id: column["id"], name: "Someday")
    assert_equal "Someday", Boards::Column.find(column["id"]).name
    moved_col = call!("column_move", tool_id: board.id, column_id: column["id"], position: 1)
    assert_equal 0, moved_col["position"]
    assert_equal column["id"], board.board.columns.order(:position).first.id
    call!("column_delete", tool_id: board.id, column_id: column["id"], confirm: true)
    assert_not Boards::Column.exists?(column["id"])
  end

  test "an unknown column or person says what there is" do
    board = tools(:project_board)
    assert_includes call("card_create", tool_id: board.id, title: "X", column: "Nowhere"), "there are:"
    assert_includes call("card_create", tool_id: board.id, title: "X", assignee: "nobody-at-all"), "Nobody"
  end

  test "todos" do
    todo = tools(:my_todos)
    item = call!("todo_create", tool_id: todo.id, title: "Call back", due: "today", repeat: "weekly")
    record = Todos::Item.find(item["id"])
    assert_equal [ "weekly", Date.current ], [ record.recurrence_rule, record.due_date ]

    call!("todo_update", tool_id: todo.id, todo_id: record.id, title: "Call Ann back", repeat: "none")
    assert_equal [ "Call Ann back", nil ], record.reload.then { [ it.title, it.recurrence_rule ] }

    call!("todo_finish", tool_id: todo.id, todo_id: record.id)
    assert record.reload.completed_at
    call!("todo_reopen", tool_id: todo.id, todo_id: record.id)
    assert_nil record.reload.completed_at

    list = call!("todolist_create", tool_id: todo.id, title: "Later")
    call!("todolist_rename", tool_id: todo.id, list_id: list["id"], title: "Someday")
    moved_list = call!("todolist_move", tool_id: todo.id, list_id: list["id"], position: 1)
    assert_equal 0, moved_list["position"]
    assert_equal list["id"], todo.todo_lists.order(:position).first.id
    call!("todo_move", tool_id: todo.id, todo_id: record.id, list: "Someday")
    assert_equal list["id"], record.reload.todo_list_id

    comment = call!("todo_comment", tool_id: todo.id, todo_id: record.id, text: "<p>Done <b>soon</b></p>", html: true)
    assert_includes Todos::Comment.find(comment["id"]).body.to_s, "<b>soon</b>"
    edited = call!("todo_edit_comment", tool_id: todo.id, todo_id: record.id, comment_id: comment["id"], text: "Done today")
    assert_equal "Done today", edited["body"]
    assert_not_nil edited["edited_at"]
    call!("todo_uncomment", tool_id: todo.id, todo_id: record.id, comment_id: comment["id"], confirm: true)
    todo_attached = call!("todo_attach", tool_id: todo.id, todo_id: record.id, files: [ base64_file("list.csv", "a,b\n1,2\n") ])
    assert_equal 1, record.reload.attachments.count
    call!("todo_detach", tool_id: todo.id, todo_id: record.id, attachment_id: todo_attached["items"].first["id"], confirm: true)
    assert_equal 0, record.reload.attachments.count

    call!("todo_delete", tool_id: todo.id, todo_id: record.id, confirm: true)
    call!("todolist_delete", tool_id: todo.id, list_id: list["id"], confirm: true)
    assert_not Todos::List.exists?(list["id"])
  end

  test "docs" do
    docs = tools(:my_docs)
    document = call!("doc_create", tool_id: docs.id, title: "Plan", content: "Step one\nStep two")
    record = Docs::Document.find(document["id"])
    assert_includes record.content.to_s, "Step one<br>Step two"

    call!("doc_update", tool_id: docs.id, document_id: record.id, content: "<h1>Plan</h1>", html: true)
    assert_includes record.reload.content.to_s, "<h1>Plan</h1>"

    md_doc = call!("doc_create", tool_id: docs.id, title: "Notes", content: "# Notes\n\n- **First**", markdown: true)
    md_record = Docs::Document.find(md_doc["id"])
    assert_includes md_doc["content_html"], "<h1>Notes</h1>"
    assert_includes md_doc["content_html"], "<strong>First</strong>"
    assert_equal "# Notes\n\n- **First**", md_doc["content_markdown"]

    appended = call!("doc_append", tool_id: docs.id, document_id: md_record.id, content: "- Second item", markdown: true, if_updated_at: md_doc["updated_at"])
    assert_includes appended["content_html"], "<li>Second item</li>"

    edited = call!("doc_edit", tool_id: docs.id, document_id: md_record.id, replace: "Second item", with: "**Second** item", markdown: true, if_updated_at: appended["updated_at"])
    assert_includes edited["content_html"], "<strong>Second</strong> item"

    stale = call("doc_update", tool_id: docs.id, document_id: md_record.id, title: "Stale", if_updated_at: md_doc["updated_at"])
    assert_includes stale, "updated since then"

    conflict_flags = call("doc_create", tool_id: docs.id, title: "Bad", content: "x", html: true, markdown: true)
    assert_includes conflict_flags, "not both"

    call!("doc_delete", tool_id: docs.id, document_id: record.id, confirm: true)
    assert record.reload.trashed?
    call!("doc_restore", tool_id: docs.id, document_id: record.id)
    assert_not record.reload.trashed?
  end

  test "markdown works in card comments, todo comments, chat and mail drafts through MCP" do
    board = tools(:project_board)
    card = cards(:first_task)
    card_comment = call!("card_comment", tool_id: board.id, card_id: card.id, text: "Looks **great**", markdown: true)
    assert_includes card_comment["body_html"], "<strong>great</strong>"
    assert_not card_comment.key?("body_markdown")

    todo = tools(:my_todos)
    item = todo_items(:pending_one)
    todo_comment = call!("todo_comment", tool_id: todo.id, todo_id: item.id, text: "Done *soon*", markdown: true)
    assert_includes todo_comment["body_html"], "<em>soon</em>"

    chat_type = ToolType.find_or_create_by!(slug: "chat") { it.name = "Chat"; it.icon = "message-circle"; it.enabled = true }
    chat = Tool.create!(name: "MD Chat", tool_type: chat_type, owner: @user)
    msg = call!("chat_post", tool_id: chat.id, text: "Deploy `v2` **now**", markdown: true)
    assert_includes msg["body_html"], "<code>v2</code>"
    assert_includes msg["body_html"], "<strong>now</strong>"

    mail = tools(:my_mail)
    draft = call!("mail_draft", tool_id: mail.id, to: "ann@example.com", subject: "Update", body: "# Hi\n\n- Point **one**", markdown: true)
    assert_includes Mails::Message.find(draft["id"]).body_html, "<h1>Hi</h1>"
    assert_includes Mails::Message.find(draft["id"]).body_html, "<strong>one</strong>"

    # Tables and task lists are produced only for documents, not chat, comments, or descriptions
    gfm = "| Name | Role |\n| --- | --- |\n| Alice | Dev |\n\n- [ ] Task one\n- [x] Task two"
    docs = tools(:my_docs)
    doc = call!("doc_create", tool_id: docs.id, title: "Table Doc", content: gfm, markdown: true)
    assert_includes doc["content_html"], "<table>"
    assert_includes doc["content_html"], 'data-type="taskList"'
    assert_equal gfm, doc["content_markdown"]

    doc_appended = call!("doc_append", tool_id: docs.id, document_id: doc["id"], content: "- [ ] Third task", markdown: true)
    assert_includes doc_appended["content_html"], "Third task"
    assert_includes doc_appended["content_markdown"], "- [ ] Third task"

    chat_gfm = call!("chat_post", tool_id: chat.id, text: gfm, markdown: true)
    assert_not_includes chat_gfm["body_html"], "<table"
    assert_not_includes chat_gfm["body_html"], "<input"
    assert_not_includes chat_gfm["body_html"], 'data-type="taskList"'

    card_gfm = call!("card_comment", tool_id: board.id, card_id: card.id, text: gfm, markdown: true)
    assert_not_includes card_gfm["body_html"], "<table"
    assert_not_includes card_gfm["body_html"], "<input"

    todo_gfm = call!("todo_comment", tool_id: todo.id, todo_id: item.id, text: gfm, markdown: true)
    assert_not_includes todo_gfm["body_html"], "<table"
    assert_not_includes todo_gfm["body_html"], "<input"
  end

  test "chat" do
    chat_type = ToolType.find_or_create_by!(slug: "chat") { it.name = "Chat"; it.icon = "message-circle"; it.enabled = true }
    tool = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: @user)

    message = call!("chat_post", tool_id: tool.id, text: "Hello")
    record = tool.chat.messages.find(message["id"])
    assert record.agent?

    with_file = call!("chat_post", tool_id: tool.id, reply_to_id: record.id, files: [ base64_file("a.txt", "file text") ])
    assert_equal 1, tool.chat.messages.find(with_file["id"]).files.count

    call!("chat_edit", tool_id: tool.id, message_id: record.id, text: "Hello all")
    assert_equal "Hello all", record.reload.body.to_plain_text
    call!("chat_react", tool_id: tool.id, message_id: record.id, emoji: "👍")
    call!("chat_react", tool_id: tool.id, message_id: record.id, emoji: "👍", remove: true)
    call!("chat_read", tool_id: tool.id)
    call!("chat_delete", tool_id: tool.id, message_id: record.id, confirm: true)
    assert_not tool.chat.messages.exists?(record.id)
  end

  test "workspace" do
    tool = call!("tool_create", name: "Ideas", type: "todos")
    call!("tool_rename", tool_id: tool["id"], name: "Good ideas")
    assert_equal "Good ideas", Tool.find(tool["id"]).name

    notification = @user.notifications.first
    call!("notification_read", notification_id: notification.id) if notification
    assert call!("notification_read").key?("marked_as_read")
  end

  test "calendar" do
    calendar = tools(:my_calendar)
    day = Date.tomorrow.iso8601
    appointment = call!("appointment_create", tool_id: calendar.id, title: "Flavor lab", starts: "#{day} 14:00", ends: "#{day} 15:00",
      location: "Kitchen", repeat: "weekly", repeat_ends: "count", repeat_count: 3)
    record = Calendars::Event.find(appointment["id"])
    assert_equal "Flavor lab", record.summary
    assert appointment["recurring"]

    occurrence_ref = record.starts_at.iso8601
    refused = call("appointment_update", tool_id: calendar.id, appointment_id: record.id, occurrence: occurrence_ref, reminders: [ "15m" ])
    assert_includes refused, "reminders"

    call!("appointment_update", tool_id: calendar.id, appointment_id: record.id, title: "Flavor lab 2", repeat: "none")
    assert_equal "Flavor lab 2", record.reload.summary
    updated = call!("appointment_update", tool_id: calendar.id, appointment_id: record.id, reminders: [ "1h", "15m" ])
    assert_equal [ 15, 60 ], updated["reminders"].map { it["minutes"] }
    call!("appointment_update", tool_id: calendar.id, appointment_id: record.id, reminders: [])
    assert_equal [], record.reload.reminders
    call!("appointment_delete", tool_id: calendar.id, appointment_id: record.id, confirm: true)
    assert_not Calendars::Event.exists?(record.id)
    assert call!("calendar_sync", tool_id: calendar.id).key?("status")

    invite = mails_messages(:inbox_unread).calendar_invites.create!(
      uid: "mcp-invite@example.com",
      method: "REQUEST",
      summary: "Tasting",
      starts_at: Time.utc(2030, 3, 1, 14),
      ends_at: Time.utc(2030, 3, 1, 15),
      status: "pending"
    )
    accepted = call!("appointment_respond", tool_id: calendar.id, invite_id: invite.id, response: "accept", calendar: "Work")
    assert_equal "accepted", accepted["status"]
    assert_equal "Work", accepted.dig("calendar", "name")

    second_invite = mails_messages(:inbox_read).calendar_invites.create!(
      uid: "mcp-decline@example.com",
      method: "REQUEST",
      summary: "Optional",
      starts_at: Time.utc(2030, 3, 2, 14),
      ends_at: Time.utc(2030, 3, 2, 15),
      status: "pending"
    )
    declined = call!("appointment_respond", tool_id: calendar.id, invite_id: second_invite.id, response: "decline")
    assert_equal "declined", declined["status"]
  end

  test "files" do
    files = tools(:my_files)
    folder = call!("folder_create", tool_id: files.id, name: "Notes")
    uploaded = call!("file_upload", tool_id: files.id, folder_id: folder["id"], files: [ base64_file("todo.md", "# Todo") ])
    file = uploaded["items"].sole
    assert_equal folder["id"], Files::Item.find(file["id"]).folder_id

    call!("file_rename", tool_id: files.id, file_id: file["id"], name: "done.md")
    call!("file_move", tool_id: files.id, file_id: file["id"])
    assert_equal [ "done.md", nil ], Files::Item.find(file["id"]).then { [ it.name, it.folder_id ] }

    other = call!("folder_create", tool_id: files.id, name: "Archive")
    call!("folder_rename", tool_id: files.id, folder_id: folder["id"], name: "Old notes")
    call!("folder_move", tool_id: files.id, folder_id: folder["id"], to_folder_id: other["id"])
    assert_equal other["id"], Files::Folder.find(folder["id"]).parent_id

    call!("file_delete", tool_id: files.id, file_id: file["id"], confirm: true)
    assert Files::Item.find(file["id"]).trashed?
    call!("file_restore", tool_id: files.id, file_id: file["id"])
    assert_not Files::Item.find(file["id"]).trashed?

    call!("folder_delete", tool_id: files.id, folder_id: other["id"], confirm: true)
    assert Files::Folder.find(folder["id"]).trashed?
    call!("folder_restore", tool_id: files.id, folder_id: other["id"])
    assert_not Files::Folder.find(folder["id"]).trashed?
  end

  test "mail: flags, folders and the trash" do
    mails_accounts(:primary).update!(synced_folders: %w[INBOX Sent Trash].to_json)
    mail = tools(:my_mail)
    message = mails_messages(:inbox_unread)
    args = { tool_id: mail.id, mail_id: message.id }

    call!("mail_read", **args)
    assert message.reload.read
    call!("mail_unread", **args)
    call!("mail_star", **args)
    assert message.reload.starred
    call!("mail_unstar", **args)
    call!("mail_archive", **args)
    call!("mail_unarchive", **args)
    assert_includes call("mail_move", **args, folder: "trash"), "a view"
    call!("mail_trash", **args)
    assert message.reload.trashed?
    call!("mail_restore", **args)
    assert_not message.reload.trashed?
    bulk = call!("mail_bulk", tool_id: mail.id, action: "archive", mail_ids: [ message.id, mails_messages(:inbox_read).id ])
    assert_equal 2, bulk["count"]
    assert message.reload.archived
    call!("mail_bulk", tool_id: mail.id, action: "unarchive", mail_ids: [ message.id, mails_messages(:inbox_read).id ])
    assert_not message.reload.archived
    assert_no_enqueued_jobs only: MailBulkActionJob do
      refused = call("mail_bulk", tool_id: mail.id, action: "archive", select_all: true, query: "from:sender@example.com")
      assert_includes refused, "confirm: true"
    end
    queued = call!("mail_bulk", tool_id: mail.id, action: "archive", select_all: true, query: "from:sender@example.com", confirm: true)
    assert_equal true, queued["queued"]
    assert_equal 1, queued["count"]

    connect_to_imap(FakeImapServer.new(folders: [ "INBOX" ])) do
      folder = call!("mail_folder_create", tool_id: mail.id, name: "Clients")
      assert_equal "Clients", folder["folder"]
    end

    assert call!("mail_sync", tool_id: mail.id).key?("status")
    assert call!("mail_sync_status", tool_id: mail.id).key?("status")
  end

  test "mail: remembered contacts are renamed and removed" do
    mail = tools(:my_mail)
    contact = mails_accounts(:primary).contacts.create!(email_address: "anna@example.com", name: "Anna")

    assert_equal "Anna de Vries", call!("mail_contact_update", tool_id: mail.id, contact_id: contact.id, name: "Anna de Vries")["name"]
    assert_equal "Anna de Vries", contact.reload.name

    assert_includes call("mail_contact_delete", tool_id: mail.id, contact_id: contact.id), "confirm: true"
    assert Mails::Contact.exists?(contact.id)
    call!("mail_contact_delete", tool_id: mail.id, contact_id: contact.id, confirm: true)
    assert_not Mails::Contact.exists?(contact.id)
  end

  test "mail: internal notes are added and read through MCP" do
    mail = tools(:my_mail)
    message = mails_messages(:inbox_read)

    created = call!("mail_note", tool_id: mail.id, mail_id: message.id, text: "Picked up · fix in review", status: "picked_up")
    assert_equal "Picked up · fix in review", created["body"]
    assert_equal "picked_up", created["status"]
    assert_equal "Claude", created["via"]
    assert_equal true, created["agent"]

    listed = call!("mail_notes", tool_id: mail.id, mail_id: message.id)
    assert_equal "picked_up", listed["status"]
    assert_equal false, listed["status_stale"]
    assert_equal [ created["id"] ], listed["notes"].pluck("id")

    cleared = call!("mail_note", tool_id: mail.id, mail_id: message.id, text: "Back to queue", status: "none")
    assert_equal "none", cleared["status"]
    assert_nil call!("mail_notes", tool_id: mail.id, mail_id: message.id)["status"]
  end

  test "mail: labels are added, listed and removed through MCP" do
    mail = tools(:my_mail)
    message = mails_messages(:inbox_read)

    added = call!("mail_label", tool_id: mail.id, mail_id: message.id, action: "add", label: "Needs review")
    assert_equal "Needs review", added["label"]
    assert_equal "Needs_review", added["imap_keyword"]
    assert_equal [ "Needs review" ], added["labels"]

    shown = call!("mail_show", tool_id: mail.id, mail_id: message.id)
    assert_equal [ "Needs review" ], shown["labels"]

    filtered = call!("mail_list", tool_id: mail.id, label: "Needs review")
    assert_equal [ message.id ], filtered["conversations"].pluck("id")

    removed = call!("mail_label", tool_id: mail.id, mail_id: message.id, action: "remove", label: "Needs review")
    assert_equal({ "done" => true }, removed)
    assert_empty message.labels
  end

  test "mail: junk where the server has a junk folder" do
    mail = tools(:my_mail)
    message = mails_messages(:inbox_read)
    mails_accounts(:primary).update!(synced_folders: %w[INBOX Sent Junk].to_json)
    call!("mail_junk", tool_id: mail.id, mail_id: message.id)
    assert_equal "Junk", message.reload.folder
    call!("mail_not_junk", tool_id: mail.id, mail_id: message.id)
    assert_equal "INBOX", message.reload.folder
  end

  test "mail: drafts, replies and forwards are drafts until mail_send sends one" do
    mails_accounts(:primary).update!(synced_folders: %w[INBOX Sent Drafts Trash].to_json)
    mail = tools(:my_mail)
    smtp = FakeSmtp.new
    SmtpSendService.singleton_class.define_method(:new) { |*| smtp }

    draft = call!("mail_draft", tool_id: mail.id, to: "ann@example.com", subject: "Hello", body: "Hi Ann",
      files: [ base64_file("offer.txt", "the offer") ])
    assert draft["draft"] || draft.dig("messages", 0, "draft") || draft["id"]
    draft_id = draft["id"]
    call!("mail_update", tool_id: mail.id, draft_id:, subject: "Hello again", cc: "bob@example.com")
    assert_equal "Hello again", Mails::Message.find(draft_id).subject
    call!("mail_update", tool_id: mail.id, draft_id:, cc: "")
    assert_empty Mails::Message.find(draft_id).cc_addresses_list, "an empty field clears it"

    original = mails_messages(:inbox_unread)
    reply = call!("mail_reply", tool_id: mail.id, mail_id: original.id, body: "Thanks!", all: true)
    assert_equal "Re: #{original.subject.sub(/\ARe:\s*/i, "")}", reply["subject"]
    assert_equal [ original.from_address ], reply["to"]

    forward = call!("mail_forward", tool_id: mail.id, mail_id: original.id, to: "bob@example.com", body: "FYI")
    assert_match(/\AFwd: /, forward["subject"])
    call!("mail_discard", tool_id: mail.id, draft_id: forward["id"])
    assert Mails::Message.find(forward["id"]).trashed?

    assert_includes call("mail_send", tool_id: mail.id, draft_id:), "confirm: true"
    assert_empty smtp.sent
    sent = call!("mail_send", tool_id: mail.id, draft_id:, confirm: true)
    assert_equal [ "ann@example.com" ], sent["to"]
    assert_equal "Hello again", smtp.sent.sole[:subject]
    assert_equal [ "offer.txt" ], Array(smtp.sent.sole[:attachments]).map { it[:filename] || it["filename"] }
  ensure
    SmtpSendService.singleton_class.remove_method(:new) if SmtpSendService.singleton_class.method_defined?(:new, false)
  end

  test "the theme" do
    assert call!("appearance_show").key?("themes")
    call!("appearance_update", theme: "gruvbox")
    assert_equal "gruvbox", @user.reload.theme_name
    call!("appearance_update", theme: nil)
    assert_nil @user.reload.theme_name
    call!("appearance_update", color_scheme: "dark")
    assert_equal "dark", @user.reload.color_scheme
    call!("appearance_update", color_scheme: "system")
    assert_nil @user.reload.color_scheme
  end

  test "sync status and share links" do
    assert call!("calendar_sync_status", tool_id: tools(:my_calendar).id).key?("status")

    files = tools(:my_files)
    folder = call!("folder_create", tool_id: files.id, name: "Unshared")
    assert_equal({ "done" => true }, call!("folder_share", tool_id: files.id, folder_id: folder["id"]))
  end

  test "mail: a reply quotes what it answers, changed, or nothing" do
    mail = tools(:my_mail)
    original = mails_messages(:inbox_unread)

    plain = call!("mail_reply", tool_id: mail.id, mail_id: original.id, body: "Yes")
    assert_equal original.id, Mails::Message.find(plain["id"]).quoted_message_id

    changed = call!("mail_reply", tool_id: mail.id, mail_id: original.id, body: "Yes", quote_html: "<p>Only this part</p>")
    assert_includes Mails::Message.find(changed["id"]).quote_html, "Only this part"

    bare = call!("mail_reply", tool_id: mail.id, mail_id: original.id, body: "Yes", no_quote: true)
    assert_nil Mails::Message.find(bare["id"]).quoted_message_id
    call!("mail_update", tool_id: mail.id, draft_id: plain["id"], no_quote: true)
    assert_nil Mails::Message.find(plain["id"]).quoted_message_id
  end

  private

  def call(name, **arguments)
    mcp_call(@token, @session, name, **arguments)
  end

  # Calls a tool and fails the test with its message when it didn't work
  def call!(name, **arguments)
    result = call(name, **arguments)
    assert_kind_of Hash, result, "#{name}: #{result}"
    result
  end

  def base64_file(name, content)
    { name:, content_base64: Base64.strict_encode64(content) }
  end
end
