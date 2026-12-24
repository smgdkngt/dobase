module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user, :access_token

    # Ending a session closes its connections (Session). One that was just opening then,
    # or that never heard it, is found out by the next thing it asks, or within a minute
    # (config/initializers/action_cable_sessions.rb).
    before_command { throw :abort if close_without_session }

    def connect
      set_current_user || reject_unauthorized_connection
    end

    # True when this connection's session is over, and it is closed
    def close_without_session
      return false if @session_id.nil? || Session.exists?(@session_id)

      close(reason: ActionCable::INTERNAL[:disconnect_reasons][:unauthorized], reconnect: false)
      true
    end

    private
      # A connection that carries an access token is that token's alone, as a request
      # is (Authentication): it never falls back on a session. What it may open is one
      # channel, EventsChannel (ApplicationCable::Channel refuses it the others).
      def set_current_user
        if request.authorization.to_s.start_with?("Bearer ")
          token, = ActionController::HttpAuthentication::Token.token_and_options(request)
          if (self.access_token = AccessToken.authenticate(token))
            access_token.record_usage
            self.current_user = access_token.user
          end
        elsif (session = Session.find_by(id: cookies.signed[:session_id])) && session.user.active? && !session.stale?
          @session_id = session.id
          self.current_user = session.user
        end
      end
  end
end
