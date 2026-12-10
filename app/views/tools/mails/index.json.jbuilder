json.tool do
  json.partial! "tools/tool", tool: @tool
end
json.account do
  json.(@mail_account, :email_address, :display_name)
end
json.url tool_mails_url(@tool, folder: @current_folder)

json.folder @current_folder
json.page @page
json.total_pages @total_pages
json.total_count @total_count
json.counts do
  json.inbox_unread @inbox_unread
  json.drafts @drafts_count
  json.trash @trash_count
  json.junk_unread @junk_unread if @junk_unread
  json.folders @custom_folder_unread if @custom_folder_unread.any?
end
if @searching
  json.search do
    json.query @search_query.raw
    json.in @searching_in
    json.sort @sort
  end
end
json.folders @mail_account.views
json.custom_folders @custom_folders
json.labels @account_labels

json.conversations @conversations do |conversation|
  json.extract! conversation, :id, :thread_id, :subject, :from, :from_address, :preview, :sent_at,
    :read, :starred, :draft, :has_attachments, :unread_count, :participants, :folder, :status, :status_stale, :labels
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
  json.url conversation[:draft] ? new_tool_mail_url(@tool, draft_id: conversation[:id]) : tool_mail_url(@tool, conversation[:id], folder: (@searching ? conversation[:folder] : @current_folder))
end
