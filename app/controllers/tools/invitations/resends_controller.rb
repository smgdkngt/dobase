# frozen_string_literal: true

module Tools
  module Invitations
    class ResendsController < ApplicationController
      include ToolAuthorization

      before_action :set_tool
      before_action -> { authorize_tool_owner!(@tool) }
      # Invitations go out by email
      restrict_in_demo only: :create

      def create
        invitation = @tool.invitations.where.not(status: "accepted").find(params[:invitation_id])

        if invitation.update(status: "pending", expires_at: 7.days.from_now, invited_by: current_user)
          CollaboratorMailer.invitation(invitation).deliver_later
          notify_invitation(invitation)
          redirect_to edit_tool_path(@tool, tab: "collaborators"), notice: _("Invitation resent.")
        else
          redirect_to edit_tool_path(@tool, tab: "collaborators"), alert: invitation.errors.full_messages.first
        end
      end

      private

      def set_tool
        @tool = Tool.find(params[:tool_id])
      end

      def notify_invitation(invitation)
        invited_user = User.find_by(email_address: invitation.email)
        return unless invited_user&.address_known?

        remove_existing_notifications(invited_user, invitation)
        ToolInvitationNotifier.with(
          invitation: invitation,
          tool: @tool,
          invited_by: current_user,
          recipient_user: invited_user
        ).deliver(invited_user)
        invited_user.prune_notifications!
      end

      def remove_existing_notifications(user, invitation)
        existing = user.notifications.joins(:event)
          .where(noticed_events: { type: "ToolInvitationNotifier" })
          .includes(:event)
          .select { |n| n.event.params[:invitation]&.id == invitation.id && Array(n.event.params[:tool_ids]).empty? }
        return if existing.empty?

        event_ids = existing.map(&:event_id).uniq
        Noticed::Notification.where(id: existing.map(&:id)).delete_all
        orphaned = Noticed::Event.where(id: event_ids).left_joins(:notifications).where(noticed_notifications: { id: nil }).pluck(:id)
        Noticed::Event.where(id: orphaned).delete_all if orphaned.any?
      end
    end
  end
end
