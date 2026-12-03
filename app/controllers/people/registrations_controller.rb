# frozen_string_literal: true

module People
  class RegistrationsController < ApplicationController
    include AdminAuthorization

    def update
      open_registration = params[:open_registration] == "true"
      Installation.set_open_registration!(open_registration)
      message = open_registration ? _("Open registration enabled.") : _("Registration is by invitation only.")
      redirect_to people_path, notice: message
    end
  end
end
