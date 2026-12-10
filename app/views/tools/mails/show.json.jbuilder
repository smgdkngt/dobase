json.id @message.id
json.thread_id @message.thread_id
json.subject @message.normalized_subject.presence || "(No subject)"
json.status @conversation_status
json.status_stale @conversation_status_stale
json.labels @conversation_labels.map(&:name)
json.account do
  json.(@mail_account, :email_address, :display_name)
end

json.messages @conversation_messages, partial: "tools/mails/message", as: :message, tool: @tool
json.notes @conversation_notes, partial: "tools/mails/notes/note", as: :note
