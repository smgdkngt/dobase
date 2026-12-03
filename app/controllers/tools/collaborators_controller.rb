# frozen_string_literal: true

module Tools
  class CollaboratorsController < ApplicationController
    include ToolAuthorization

    before_action :set_tool
    before_action -> { authorize_tool_owner!(@tool) }, except: [ :leave ]
    before_action -> { authorize_tool_access!(@tool) }, only: [ :leave ]
    # Invitations go out by email
    restrict_in_demo only: :create

    def leave
      collaborator = @tool.collaborators.find_by(user: current_user)
      unless collaborator
        redirect_to root_path, alert: _("You are not a collaborator on this tool.") and return
      end

      if collaborator.role == "owner" && @tool.collaborators.owners.count == 1
        redirect_to edit_tool_path(@tool, tab: "collaborators"), alert: _("You are the only owner. Promote another owner before leaving.")
        return
      end

      collaborator.destroy
      current_user.update_column(:last_visited_path, nil)
      redirect_to root_path, notice: _("You left %{name}.", name: @tool.name)
    end

    # Said in the settings dialog the form is in, on the collaborators tab: drawn
    # again in its frame with how it went, keeping an address that was refused
    def create
      email = params[:email]&.downcase&.strip

      return refuse_invitation(email, _("You cannot invite yourself.")) if email == current_user.email_address
      return refuse_invitation(email, _("Invitation already pending.")) if @tool.invitations.active.exists?(email: email)

      # Any earlier invitation for this address is spent — declined, accepted or
      # expired — since an active one returned above. Clear it out: the database
      # only allows one pending invitation per address.
      @tool.invitations.where(email: email).destroy_all

      invitation = @tool.invitations.build(email: email, invited_by: current_user)

      if invitation.save
        CollaboratorMailer.invitation(invitation).deliver_later
        notify_invitation(invitation, email)
        show_collaborators notice: _("Invitation sent to %{email}.", email: email)
      else
        refuse_invitation(email, invitation.errors.full_messages.first)
      end
    end

    def update
      collaborator = @tool.collaborators.find(params[:id])
      role = params[:role].presence_in(Collaborator::ROLES) || "owner"

      if role == "collaborator" && collaborator.role == "owner" && @tool.collaborators.owners.count <= 1
        redirect_to edit_tool_path(@tool, tab: "collaborators"), alert: _("At least one owner is required.")
        return
      end

      collaborator.update!(role: role)
      notice = role == "owner" ?
        _("%{name} is now an owner.", name: collaborator.user.name) :
        _("%{name} is now a collaborator.", name: collaborator.user.name)
      redirect_to edit_tool_path(@tool, tab: "collaborators"), notice: notice
    end

    def destroy
      collaborator = @tool.collaborators.find(params[:id])
      if collaborator.role == "owner"
        redirect_to edit_tool_path(@tool, tab: "collaborators"), alert: _("Cannot remove an owner.")
      else
        collaborator.destroy
        redirect_to edit_tool_path(@tool, tab: "collaborators")
      end
    end

    private

    def refuse_invitation(email, alert)
      @email = email
      show_collaborators alert: alert, status: :unprocessable_entity
    end

    def show_collaborators(status: :ok, **message)
      message.each { |type, text| flash.now[type] = text }
      @open_tab = "collaborators"
      render "tools/edit", status: status, formats: :html
    end

    def set_tool
      @tool = Tool.active.find(params[:tool_id])
    end

    def notify_invitation(invitation, email)
      invited_user = User.find_by(email_address: email)
      return unless invited_user

      ToolInvitationNotifier.with(
        invitation: invitation,
        tool: @tool,
        invited_by: current_user,
        recipient_user: invited_user
      ).deliver(invited_user)
      invited_user.prune_notifications!
    end
  end
end
