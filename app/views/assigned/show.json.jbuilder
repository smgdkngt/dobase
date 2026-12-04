# frozen_string_literal: true

json.today @work.today.iso8601
json.due @work.due
json.kind @work.kind
json.mine @work.mine?
json.counts @work.counts
json.groups do
  AssignedWork::GROUPS.each do |group|
    json.set! group do
      json.array! @work.grouped[group] do |entry|
        json.kind entry.kind
        json.id entry.id
        json.ref entry.ref
        json.title entry.title
        json.due_date entry.due_date&.iso8601
        json.group entry.group.to_s
        json.tool_id entry.tool.id
        json.tool_name entry.tool.display_name
        json.container entry.container
        json.color entry.color
        json.recurrence_rule entry.recurrence_rule
        json.partial! "users/optional_user", key: "assignee", user: entry.assignee
        json.url absolute_url(entry.path)
      end
    end
  end
end
