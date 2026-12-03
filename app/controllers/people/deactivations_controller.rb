# frozen_string_literal: true

module People
  class DeactivationsController < ApplicationController
    include AdminAuthorization

    def create
      user = User.find(params[:person_id])

      if user == current_user
        redirect_to people_path, alert: _("You cannot deactivate your own account.")
      elsif user.admin? && User.active.admins.count <= 1
        redirect_to people_path, alert: _("Cannot deactivate the last administrator.")
      else
        user.deactivate!
        redirect_to people_path, notice: _("%{name} has been deactivated.", name: user.name)
      end
    end

    def destroy
      user = User.find(params[:person_id])
      user.reactivate!
      redirect_to people_path, notice: _("%{name} has been reactivated.", name: user.name)
    end
  end
end
