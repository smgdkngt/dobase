# frozen_string_literal: true

json.mail_id @message.id
json.thread_key @message.thread_key
json.status @status
json.notes @notes, partial: "tools/mails/notes/note", as: :note
