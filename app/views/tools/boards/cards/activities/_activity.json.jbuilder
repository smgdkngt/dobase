json.id activity.id
json.(activity, :kind, :detail, :created_at)
json.partial! "users/optional_user", key: "user", user: activity.user
