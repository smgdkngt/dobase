json.(file, :id, :name, :content_type, :file_size, :folder_id)
if file.respond_to?(:hit_folder_path)
  json.folder_path file.hit_folder_path.presence
  json.excerpt ::Files::SearchIndex.excerpt_from(file.hit_snippet)
end
json.partial! "users/optional_user", key: "creator", user: file.created_by
json.shared file.share.present?
json.url tool_files_item_url(tool, file)
json.download_url tool_files_item_download_url(tool, file)
json.preview_url file.file.attached? ? file_preview_url(tool, file.file, format: :json) : nil
json.(file, :created_at, :updated_at)
