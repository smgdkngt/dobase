# frozen_string_literal: true

class PushSubscriptionsController < ApplicationController
  wrap_parameters false
  before_action :require_web_push

  def create
    existing = PushSubscription.find_by(endpoint: subscription_params[:endpoint].to_s)
    same_browser_session = existing.present? &&
      session[:push_subscription_id].present? &&
      session[:push_subscription_id] == existing.id

    subscription = PushSubscription.subscribe!(
      user: current_user,
      session: Current.session,
      endpoint: subscription_params[:endpoint],
      p256dh: subscription_params[:p256dh],
      auth: subscription_params[:auth],
      user_agent: request.user_agent,
      replace: same_browser_session
    )
    session[:push_subscription_id] = subscription.id
    render json: { id: subscription.id }, status: :created
  rescue ActiveRecord::RecordInvalid => error
    render json: { errors: error.record.errors.full_messages }, status: :unprocessable_entity
  rescue ActiveRecord::RecordNotUnique
    conflict = PushSubscription.new
    conflict.errors.add(:endpoint, :taken)
    render json: { errors: conflict.errors.full_messages }, status: :unprocessable_entity
  end

  def destroy
    subscription = current_user.push_subscriptions.find_by(endpoint: params[:endpoint].to_s)
    if subscription
      session.delete(:push_subscription_id) if session[:push_subscription_id] == subscription.id
      subscription.destroy
    end
    head :no_content
  end

  private

  def require_web_push
    head :not_found unless PushNotifications.configured?
  end

  def subscription_params
    params.permit(:endpoint, :p256dh, :auth)
  end
end
