theme = current_user.theme(scheme)

json.name theme&.name
json.label theme&.label
json.mode theme&.mode
json.custom current_user.theme_colors.present? && theme&.name == current_user.theme_name
# The palette the theme is made from, for a client that draws itself (the CLI's app)
json.colors theme&.palette&.transform_values(&:to_s)
# What a page puts on <html>: see services/theme.js
json.typeface current_user.typeface
json.color_scheme current_user.color_scheme || "system"
json.merge! Theme.payload(theme, current_user.typeface, scheme: current_user.color_scheme).slice(:version, :style, :chrome_color)
json.mode current_user.color_scheme if theme.nil?

# One theme for when the system is light and one for when it is dark, and which
json.follows_system current_user.theme_follows_system?
if current_user.theme_follows_system?
  %w[light dark].each do |slot|
    worn = current_user.theme(slot)
    json.set!(slot) { json.name worn&.name; json.label worn&.label || Rails.application.config.x.app.name }
  end
end

json.themes Theme.all do |built_in|
  json.(built_in, :name, :label, :mode)
end

json.clock current_user.clock
json.date_order current_user.date_order
json.clock_in_use date_time_format.clock
json.date_order_in_use date_time_format.date_order
