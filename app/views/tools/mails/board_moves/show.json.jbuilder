json.mail_id @message.id
json.thread_key @message.thread_key
json.column @column
json.status @status
json.archived @archived
json.note do
  json.partial! "tools/mails/notes/note", note: @note
end
