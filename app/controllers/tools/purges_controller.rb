# frozen_string_literal: true

module Tools
  class PurgesController < ApplicationController
    include ToolAuthorization

    before_action :set_tool
    before_action :require_owner

    def destroy
      name = @tool.name
      @tool.destroy!
      redirect_to tools_trash_path, notice: _("%{name} permanently deleted.", name: name)
    end

    private

    def require_owner
      return if can_manage?(@tool)

      respond_to do |format|
        format.json { render json: { error: _("Only an owner can do this.") }, status: :forbidden }
        format.any { redirect_to tools_trash_path, alert: _("Only an owner can do this.") }
      end
    end

    def set_tool
      @tool = Tool.deleted.find(params[:tool_id])
    end
  end
end
