json.url tools_trash_url

json.tools @tools do |tool|
  json.partial! "tools/tool", tool: tool
  json.deleted_at tool.deleted_at
end
