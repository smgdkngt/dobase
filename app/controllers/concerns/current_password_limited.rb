# frozen_string_literal: true

# The forms that ask someone signed in for their password again. They count their
# attempts together, per account, so a session that isn't theirs can't be used to
# find the password out by trying one form after another.
module CurrentPasswordLimited
  extend ActiveSupport::Concern

  class_methods do
    # `with` answers the attempt that is one too many
    def limit_password_attempts(with:, **options)
      rate_limit to: 10, within: 3.minutes, scope: "current-password", by: -> { current_user.id }, with: with, **options
    end
  end

  private

  # These forms are in the profile's frame: a redirect would be followed inside it, and
  # its notice read and lost there. So the page is drawn again, saying why.
  def refuse_on_security_tab(alert)
    @user = current_user
    @sessions = current_user.sessions.ordered
    @access_tokens = current_user.access_tokens.newest_first
    @push_subscriptions = PushNotifications.configured? ? current_user.push_subscriptions.newest_first : []
    @open_tab = "security"
    flash.now[:alert] = alert
    render "profiles/edit", status: :unprocessable_entity
  end

  def refuse_more_attempts
    refuse_on_security_tab(_("Too many attempts. Try again later."))
  end
end
