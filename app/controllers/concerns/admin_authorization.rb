# frozen_string_literal: true

module AdminAuthorization
  extend ActiveSupport::Concern

  included do
    before_action :require_admin
    restrict_in_demo
  end

  private

  def require_admin
    return if current_user&.admin?

    if request.format.json?
      render json: { error: "Forbidden" }, status: :forbidden
    else
      redirect_to root_path, alert: _("You don't have permission to access this page.")
    end
  end
end
