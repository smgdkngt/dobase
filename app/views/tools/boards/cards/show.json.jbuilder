json.partial! "tools/boards/cards/card", card: @card, tool: @tool
json.partial! "shared/rich_text", name: "description", rich_text: @card.description

json.column do
  json.partial! "tools/boards/columns/column", column: @card.column
end
json.partial! "users/optional_user", key: "creator", user: @card.created_by

json.comments @card.comments.includes(:user, :rich_text_body).order(:created_at),
  partial: "tools/boards/cards/comments/comment", as: :comment
json.activities @card.activities.includes(:user).recent.reverse,
  partial: "tools/boards/cards/activities/activity", as: :activity
json.activities_count @card.activities.count
json.attachments @card.attachments.includes(file_attachment: :blob),
  partial: "tools/boards/cards/attachments/attachment", as: :attachment
