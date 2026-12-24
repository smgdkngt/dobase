# frozen_string_literal: true

# A page that only listens asks nothing, so every channel looks now and then whether the
# session it was opened with is still there (ApplicationCable::Connection). On Action Cable's
# own base class for the same reason as action_cable_access_tokens.rb: a gem's channel
# doesn't inherit from the app's.
ActiveSupport.on_load(:action_cable_channel) do
  periodically :close_without_session, every: 1.minute

  private
    def close_without_session
      connection.close_without_session
    end
end
