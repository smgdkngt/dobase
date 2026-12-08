json.(folder, :id, :name, :parent_id)
json.shared folder.share.present?
json.new_since_visit new_files.include?(folder.id) if local_assigns[:new_files]
json.url tool_files_url(tool, folder_id: folder.id)
json.(folder, :created_at, :updated_at)
