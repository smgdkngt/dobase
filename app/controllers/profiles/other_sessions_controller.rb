# frozen_string_literal: true

module Profiles
  class OtherSessionsController < ApplicationController
    def destroy
      current_user.sessions.where.not(id: Current.session.id).destroy_all
      redirect_to edit_profile_path(tab: "sessions"), notice: _("All other sessions have been signed out."), status: :see_other
    end
  end
end
