# frozen_string_literal: true

module RoomsHelper
  def room_participants_summary(users)
    names = room_participant_display_names(users)
    case names.size
    when 0
      ""
    when 1
      _("%{name} is in the call", name: names.first)
    when 2, 3
      _("%{names} are in the call", names: names.to_sentence)
    else
      who = _("%{names} and %{count} more", names: names.first(2).join(_(", ")), count: names.size - 2)
      _("%{names} are in the call", names: who)
    end
  end

  def room_participant_display_names(users)
    counts = users.map { |user| user.first_name.to_s.downcase }.tally
    users.map do |user|
      counts[user.first_name.to_s.downcase] > 1 ? user.name : user.first_name
    end
  end
end
