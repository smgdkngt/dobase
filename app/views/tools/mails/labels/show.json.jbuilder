json.mail_id @message.id
json.thread_key @message.thread_key
json.label @label.name
json.imap_keyword @label.imap_atom
json.labels @labels
json.synced_to_server @mail_account.syncs_keywords?
