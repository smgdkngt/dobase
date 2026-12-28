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
      raw = [ params[:email], params[:email_entry] ].compact_blank.join(", ")
      emails = Invitation.parse_emails(raw)
      return refuse_invitation(raw.strip, _("Please enter an email address.")) if emails.empty?

      extra_tools = owned_extra_tools
      target_tools = [ @tool, *extra_tools ]

      if emails.one? && target_tools.one?
        invite_single(emails.first)
      else
        invite_many(emails, target_tools, extra_tools)
      end
    end

    def update
      collaborator = @tool.collaborators.find(params[:id])
      role = params[:role].presence_in(Collaborator::ROLES)
      return head :bad_request unless role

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

    def invite_single(email)
      return refuse_invitation(email, _("You cannot invite yourself.")) if email == current_user.email_address
      return refuse_invitation(email, _("Invitation already pending.")) if @tool.invitations.active.exists?(email: email)

      # Any earlier invitation for this address is spent — declined, accepted or
      # expired — since an active one returned above. Clear it out: the database
      # only allows one pending invitation per address.
      @tool.invitations.where(email: email).destroy_all

      invitation = @tool.invitations.build(email: email, invited_by: current_user)

      if invitation.save
        CollaboratorMailer.invitation(invitation).deliver_later
        notify_invitations([ invitation ], email)
        show_collaborators notice: _("Invitation sent to %{email}.", email: email)
      else
        refuse_invitation(email, invitation.errors.full_messages.first)
      end
    end

    def invite_many(emails, target_tools, extra_tools)
      created_by_email = {}
      rejected = []
      first_error = nil

      emails.each do |email|
        if email == current_user.email_address
          rejected << email
          first_error ||= _("You cannot invite yourself.")
          next
        end

        unless email.match?(URI::MailTo::EMAIL_REGEXP)
          rejected << email
          first_error ||= _("Invalid email address: %{address}", address: email)
          next
        end

        created = []
        target_tools.each do |tool|
          next if tool.collaborators.joins(:user).exists?(users: { email_address: email })
          next if tool.invitations.active.exists?(email: email)

          tool.invitations.where(email: email).destroy_all
          invitation = tool.invitations.create(email: email, invited_by: current_user)
          created << invitation if invitation.persisted?
        end

        created_by_email[email] = created if created.any?
      end

      if created_by_email.empty?
        @selected_tool_ids = extra_tools.map(&:id)
        return refuse_invitation(emails.join(", "), first_error || _("No new invitations were sent."))
      end

      created_by_email.each do |email, invitations|
        if invitations.one?
          CollaboratorMailer.invitation(invitations.first).deliver_later
        else
          CollaboratorMailer.invitations(invitations.map(&:id)).deliver_later
        end
        notify_invitations(invitations, email)
      end

      request_id = request.headers["X-Turbo-Request-Id"].presence
      extra_tools.each { |tool| tool.announce_change(by: request_id) }

      @email = rejected.join(", ").presence
      messages = { notice: batch_notice(created_by_email) }
      messages[:alert] = first_error if rejected.any? && first_error
      show_collaborators(**messages)
    end

    def batch_notice(created_by_email)
      people = created_by_email.size
      total = created_by_email.values.sum(&:size)
      if people == 1
        email, invitations = created_by_email.first
        if invitations.one?
          _("Invitation sent to %{email}.", email: email)
        else
          n_("Invitation sent to %{email} for %{count} tool.", "Invitations sent to %{email} for %{count} tools.",
            invitations.size, email: email)
        end
      elsif created_by_email.values.flatten.map(&:tool_id).uniq.one?
        n_("Invitation sent to %{count} person.", "Invitations sent to %{count} people.", people)
      else
        n_("Sent %{count} invitation to %{people} people.", "Sent %{count} invitations to %{people} people.",
          total, people: people)
      end
    end

    def owned_extra_tools
      extra_ids = Array(params[:tool_ids]).map(&:to_i).uniq - [ @tool.id ]
      return [] if extra_ids.empty?

      Tool.active.joins(:collaborators)
        .where(id: extra_ids, collaborators: { user_id: current_user.id, role: "owner" })
        .distinct.to_a
    end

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

    def notify_invitations(invitations, email)
      invited_user = User.find_by(email_address: email)
      return unless invited_user&.address_known?

      first = invitations.first
      payload = {
        invitation: first,
        tool: first.tool,
        invited_by: current_user,
        recipient_user: invited_user
      }
      payload[:tool_ids] = invitations.map(&:tool_id) if invitations.size > 1

      ToolInvitationNotifier.with(**payload).deliver(invited_user)
      invited_user.prune_notifications!
    end
  end
end
