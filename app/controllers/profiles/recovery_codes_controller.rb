# frozen_string_literal: true

module Profiles
  class RecoveryCodesController < ApplicationController
    include CurrentPasswordLimited

    limit_password_attempts only: :create, with: :refuse_more_attempts

    def create
      return redirect_to edit_profile_path(tab: "security") unless current_user.otp_required?

      return refuse_on_security_tab(_("Incorrect password.")) unless current_user.authenticate(params[:password].to_s)

      @recovery_codes = current_user.generate_recovery_codes
    end
  end
end
