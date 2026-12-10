# frozen_string_literal: true

json.(note, :id, :body, :status, :via, :agent, :created_at)
json.by note.byline
json.partial! "users/optional_user", key: "user", user: note.user
