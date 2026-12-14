json.tool do
  json.partial! "tools/tool", tool: @tool
end
json.account do
  json.(@mail_account, :email_address, :display_name, :archive_on_done, :notes_panel)
end
json.url tool_mails_board_url(@tool)

json.columns @columns do |column|
  json.key column.key
  json.name ::Mails::Board.column_label(column.key)
  json.total_count column.total_count
  json.has_more column.has_more
  json.conversations column.conversations do |conversation|
    json.extract! conversation, :id, :thread_id, :subject, :from, :from_address, :sent_at,
      :read, :starred, :has_attachments, :unread_count, :folder, :can_move_to_new, :status, :status_stale, :labels
    json.messages_count conversation[:count]
    if (note = conversation[:latest_note])
      json.latest_note do
        json.id note.id
        json.text note.first_line
        json.status note.status
        json.by note.byline
        json.via note.via
        json.agent note.agent
        json.created_at note.created_at
      end
    else
      json.latest_note nil
    end
    json.url tool_mail_url(@tool, conversation[:id], folder: conversation[:folder])
  end
end
