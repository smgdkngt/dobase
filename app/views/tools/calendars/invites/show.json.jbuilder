json.(@invite, :id, :method, :summary, :starts_at, :ends_at, :all_day, :location, :organizer_name, :organizer_email, :status)
if @invite.added_to_calendar
  json.calendar do
    json.(@invite.added_to_calendar, :id, :name)
  end
else
  json.calendar nil
end
json.event_id @invite.created_event_id
