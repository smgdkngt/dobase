# frozen_string_literal: true

module Tools
  class InvitationsController < ApplicationController
    include ToolAuthorization

    before_action :set_tool
    before_action -> { authorize_tool_owner!(@tool) }

    def destroy
      invitation = @tool.invitations.where.not(status: "accepted").find(params[:id])
      notice = invitation.acceptable? ? _("Invitation cancelled.") : _("Invitation removed.")
      invitation.destroy!
      redirect_to edit_tool_path(@tool, tab: "collaborators"), notice: notice
    end

    private

    def set_tool
      @tool = Tool.active.find(params[:tool_id])
    end
  end
end
