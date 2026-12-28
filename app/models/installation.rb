# frozen_string_literal: true

class Installation < ApplicationRecord
  def self.current
    find_by(id: 1) || new(id: 1)
  end

  # Without a mail server nobody gets a link by mail (config/environments/production.rb)
  def self.sends_mail?
    Rails.application.config.x.sends_mail != false
  end

  def self.open_registration?
    stored = find_by(id: 1)&.open_registration
    stored.nil? ? ENV["OPEN_REGISTRATION"] == "true" : stored
  end

  def self.set_open_registration!(enabled)
    record = create_or_find_by!(id: 1)
    record.update!(open_registration: ActiveModel::Type::Boolean.new.cast(enabled) == true)
    record
  end
end
