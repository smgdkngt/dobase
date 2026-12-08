if @file
  json.file do
    json.partial! "tools/files/items/item", file: @file, tool: @tool
  end
else
  json.folder do
    json.partial! "tools/files/folders/folder", folder: @folder, tool: @tool
  end
  json.file_count @file_count
  json.folder_count @folder_count
  json.folders @children, partial: "tools/files/folders/folder", as: :folder, tool: @tool
  json.files @files, partial: "tools/files/items/item", as: :file, tool: @tool
end
