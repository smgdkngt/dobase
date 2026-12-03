json.tool do
  json.partial! "tools/tool", tool: @tool
end
json.url tool_docs_trash_url(@tool)

json.documents @documents do |document|
  json.partial! "tools/docs/documents/document", document: document, tool: @tool
  json.trashed_at document.trashed_at
end
