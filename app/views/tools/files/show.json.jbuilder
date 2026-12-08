json.tool do
  json.partial! "tools/tool", tool: @tool
end
json.url tool_files_url(@tool, folder_id: @folder&.id, q: @query)
json.query @query if @query.present?
json.sort @sort
json.dir @dir

if @folder
  json.folder do
    json.(@folder, :id, :name, :parent_id)
  end
else
  json.folder nil
end

# From the top level down to the current folder's parent.
ancestors = @folder ? @folder.ancestors.reverse : []
json.breadcrumbs ancestors do |ancestor|
  json.(ancestor, :id, :name, :parent_id)
end

json.folders @folders.includes(:share), partial: "tools/files/folders/folder", as: :folder, tool: @tool, new_files: @new_files
json.files @files.includes(:share, :created_by), partial: "tools/files/items/item", as: :file, tool: @tool
