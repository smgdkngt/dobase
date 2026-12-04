# frozen_string_literal: true

module Profiles
  class PushSubscriptionsController < ApplicationController
    before_action :require_web_push

    def destroy
      current_user.push_subscriptions.find(params[:id]).destroy
      redirect_to edit_profile_path(tab: "notifications"), status: :see_other
    end

    private

    def require_web_push
      head :not_found unless PushNotifications.configured?
    end
  end
end
