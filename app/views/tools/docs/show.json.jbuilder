json.tool do
  json.partial! "tools/tool", tool: @tool
end
json.url tool_docs_url(@tool)
json.page @page
json.total_pages @total_pages
json.total_count @total_count
json.query @query if @query.present?

json.documents @documents, partial: "tools/docs/documents/document", as: :document, tool: @tool, changed: @changed
