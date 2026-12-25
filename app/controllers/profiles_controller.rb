# frozen_string_literal: true

class ProfilesController < ApplicationController
  include CurrentPasswordLimited

  allow_access_tokens only: :show
  restrict_in_demo only: :update, if: -> { params.dig(:user, :avatar).present? }
  before_action :set_user, only: %i[update destroy]
  # The rest of the profile saves without a password, and as often as someone likes
  limit_password_attempts only: :update, if: -> { new_password? || new_email? },
    with: -> { refuse_password(_("Too many attempts. Try again later.")) }
  limit_password_attempts only: :destroy, unless: -> { Demo.enabled? },
    with: -> { refuse_destroy(_("Too many attempts. Try again later.")) }

  def show
    respond_to do |format|
      format.html { redirect_to edit_profile_path }
      format.json { @user = current_user }
    end
  end

  def edit
    @user = current_user
    @sessions = current_user.sessions.ordered
    @access_tokens = current_user.access_tokens.newest_first
    @push_subscriptions = PushNotifications.configured? ? current_user.push_subscriptions.newest_first : []
  end

  def update
    new_password = new_password?
    new_email = new_email?
    old_email = @user.email_address

    if (new_password || new_email) && !@user.authenticate(params.dig(:user, :current_password).to_s)
      return refuse_password(_("Your current password is incorrect."))
    end

    if @user.update(profile_params)
      # A new password ends the other sessions, so someone who got into one can't stay
      @user.sessions.where.not(id: Current.session.id).destroy_all if new_password
      unless Demo.enabled?
        SecurityMailer.password_changed(@user).deliver_later if new_password
        if new_email
          SecurityMailer.email_changed(@user, old_email, old_email).deliver_later
          SecurityMailer.email_changed(@user, old_email, @user.email_address).deliver_later
        end
      end
      redirect_to edit_profile_path(tab: params[:tab].presence_in(TABS)), notice: new_password ? _("Password updated. Other sessions have been signed out.") : _("Profile updated.")
    else
      @require_password_for_email = new_email
      refuse_update
    end
  end

  def destroy
    unless Demo.enabled?
      unless @user.authenticate(params[:password].to_s)
        return refuse_destroy(_("Incorrect password."))
      end

      if @user.otp_required?
        code = params[:code].to_s.strip
        unless @user.verify_otp(code) || @user.verify_recovery_code(code)
          return refuse_destroy(_("Invalid code. Please try again."))
        end
      end
    end

    actor_name = @user.name
    sole_tools = @user.sole_owned_shared_tools.map do |tool|
      [ tool.id, tool.name, tool.collaborators.includes(:user).where.not(user_id: @user.id).map(&:user) ]
    end

    terminate_session
    @user.destroy!

    sole_tools.each do |tool_id, tool_name, recipients|
      Tool.notify_deleted(tool_id: tool_id, tool_name: tool_name, recipients: recipients, deleted_by_name: actor_name)
    end

    redirect_to new_session_path, notice: _("Your account has been deleted.")
  end

  private

  TABS = %w[profile notifications security].freeze

  def set_user
    @user = current_user
  end

  def new_password? = profile_params[:password].present?

  def new_email?
    profile_params[:email_address].present? &&
      profile_params[:email_address].to_s.strip.downcase != @user.email_address
  end

  def refuse_password(alert)
    if new_email?
      @user.email_address = profile_params[:email_address]
      @require_password_for_email = true
    end
    refuse_update(alert)
  end

  # The form that was sent comes back on the tab it was sent from, saying why. From
  # the profile dialog it comes back into the dialog (a stream), so the page the
  # dialog is over (the workspace) stays as it was.
  def refuse_update(alert = nil)
    flash.now[:alert] = alert if alert
    @sessions = current_user.sessions.ordered
    @access_tokens = current_user.access_tokens.newest_first
    @push_subscriptions = PushNotifications.configured? ? current_user.push_subscriptions.newest_first : []
    @open_tab = params[:tab].presence_in(TABS) || "profile"

    respond_to do |format|
      # Only from the dialog: the profile page has a frame of that name too, after the
      # sidebar's dialog, and a stream goes to the first one
      if params[:dialog].present?
        format.turbo_stream do
          render turbo_stream: turbo_stream.update("profile-form", partial: "profiles/settings",
            locals: { user: @user, in_dialog: true, tab: @open_tab, open_tab: @open_tab }),
            status: :unprocessable_entity
        end
      end
      format.html { render :edit, status: :unprocessable_entity }
    end
  end

  def refuse_destroy(alert)
    flash.now[:alert] = alert
    @sole_owned_shared_tools = @user.sole_owned_shared_tools.to_a
    @affected_people_count = @user.sole_owned_shared_collaborator_count(@sole_owned_shared_tools)

    respond_to do |format|
      if params[:dialog].present?
        format.turbo_stream do
          render turbo_stream: turbo_stream.update("profile-form", partial: "profiles/deletions/form",
            locals: { user: @user, sole_owned_shared_tools: @sole_owned_shared_tools, affected_people_count: @affected_people_count, in_dialog: true }),
            status: :unprocessable_entity
        end
      end
      format.html { render "profiles/deletions/new", status: :unprocessable_entity }
    end
  end

  def profile_params
    permitted = params.require(:user).permit(:first_name, :last_name, :email_address, :avatar, :timezone, :locale, :clock, :date_order, :notification_digest, :notification_level, :password, :password_confirmation)
    # Demo visitors are known by their address, which is how they are cleaned up
    permitted.delete(:email_address) if Demo.enabled?
    if permitted[:password].blank?
      permitted.delete(:password)
      permitted.delete(:password_confirmation)
    end
    permitted
  end
end
