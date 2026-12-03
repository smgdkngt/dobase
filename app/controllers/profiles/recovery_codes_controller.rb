# frozen_string_literal: true

module Profiles
  class RecoveryCodesController < ApplicationController
    def create
      return redirect_to edit_profile_path(tab: "security") unless current_user.otp_required?

      unless current_user.authenticate(params[:password].to_s)
        @user = current_user
        @sessions = current_user.sessions.ordered
        @access_tokens = current_user.access_tokens.newest_first
        @open_tab = "security"
        flash.now[:alert] = _("Incorrect password.")
        render "profiles/edit", status: :unprocessable_entity
        return
      end

      @recovery_codes = current_user.generate_recovery_codes
    end
  end
end
