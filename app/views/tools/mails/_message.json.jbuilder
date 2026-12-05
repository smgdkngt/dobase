json.(message, :id, :subject, :from_name, :from_address)
json.to message.to_addresses_list
json.cc message.cc_addresses_list
if message.draft?
  json.bcc message.bcc_addresses_list
  json.quoted_message_id message.quoted_message_id
  # What goes out below the body: the quoted mail as it was written, or as it was changed
  quote = Mails::Quote.of(message)
  json.quote quote && Mails::PlainText.from_html(quote.to_html)
  json.quote_html quote&.to_html
end
json.(message, :sent_at, :read, :starred, :archived, :trashed, :draft, :sending, :folder, :message_id, :in_reply_to, :list_unsubscribe)
json.body message.plain_text_body
json.body_html message.body_html

json.attachments message.attachments do |attachment|
  json.(attachment, :id, :filename, :content_type, :file_size)
  json.download_url attachment.file.attached? ? file_download_url(tool, attachment.file) : nil
  json.preview_url attachment.file.attached? ? file_preview_url(tool, attachment.file, format: :json) : nil
end

json.calendar_invites message.calendar_invites do |invite|
  json.(invite, :id, :method, :summary, :starts_at, :ends_at, :all_day, :location, :organizer_name, :organizer_email, :status)
end

json.url (message.draft? && !message.trashed?) ? new_tool_mail_url(tool, draft_id: message.id) : tool_mail_url(tool, message)
