json.tool do
  json.partial! "tools/tool", tool: @tool
end
json.url tool_files_trash_url(@tool)

json.folders @folders do |folder|
  json.partial! "tools/files/folders/folder", folder: folder, tool: @tool
  json.trashed_at folder.trashed_at
end

json.files @files do |file|
  json.partial! "tools/files/items/item", file: file, tool: @tool
  json.trashed_at file.trashed_at
end
