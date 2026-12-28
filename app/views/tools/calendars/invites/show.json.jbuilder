json.(@invite, :id, :method, :summary, :starts_at, :ends_at, :all_day, :location, :organizer_name, :organizer_email, :status)
# Only for who can open the calendar it went to
calendar = @invite.calendar_for(Current.user)
if calendar
  json.calendar { json.(calendar, :id, :name) }
else
  json.calendar nil
end
json.event_id(calendar && @invite.created_event_id)
