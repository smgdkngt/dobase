# frozen_string_literal: true

module People
  class TwoFactorsController < ApplicationController
    include AdminAuthorization

    def destroy
      user = User.find(params[:person_id])

      if user == current_user
        redirect_to people_path, alert: _("Manage your own two-factor authentication in your profile.")
      else
        user.reset_two_factor!
        redirect_to people_path, notice: _("Two-factor authentication reset for %{name}.", name: user.name)
      end
    end
  end
end
