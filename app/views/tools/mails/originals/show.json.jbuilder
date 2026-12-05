json.id @message.id
json.message_id @message.message_id
json.subject @message.subject
json.filename @message.eml_filename
json.download_url tool_mail_original_url(@tool, @message, format: :eml)
json.size @raw_size
json.truncated @truncated
json.raw @raw_text
