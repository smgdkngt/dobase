# Renders a rich text attribute twice: as plain text under `name`, and as HTML
# under `name_html` (send HTML back when editing to keep formatting). The HTML is
# sanitized the same way Action Text sanitizes it for the browser, so API clients
# can display it as is. Pass `markdown: true` to also include `name_markdown`.
html = if local_assigns.key?(:html)
  local_assigns[:html].to_s
elsif rich_text.body
  sanitize_action_text_content(rich_text.body).to_str
else
  ""
end
json.set! name, rich_text.to_plain_text
json.set! "#{name}_html", html
json.set! "#{name}_markdown", Markdown.from_html(html) if local_assigns[:markdown]
