# frozen_string_literal: true

class ToolsController < ApplicationController
  include ToolAuthorization

  allow_access_tokens only: %i[index show create update]

  before_action :set_tool, only: [ :show, :edit, :update, :destroy ]
  before_action -> { authorize_tool_access!(@tool) }, only: [ :show, :edit ]
  before_action -> { authorize_tool_owner!(@tool) }, only: [ :update, :destroy ]

  def index
    @tools = current_user.accessible_tools.includes(:tool_type).order(updated_at: :desc)
    @owned_tool_ids = Collaborator.where(user: current_user, role: "owner").pluck(:tool_id).to_set
    @deleted_tools_count = current_user.deleted_owned_tools.count if request.format.html?
  end

  def show
    respond_to do |format|
      # (what was said on the way here is said on the tool's page)
      format.html { flash.keep; redirect_to_tool_interface }
      format.json
    end
  end

  def new
    @tool = Tool.new
    @tool_types = ToolType.enabled.order(:name)

    if params[:tool_type_id]
      @tool.tool_type = ToolType.find_by(id: params[:tool_type_id])
    end
  end

  def create
    if Demo.enabled? && current_user.owned_tools.count >= Demo::MAX_TOOLS_PER_VISITOR
      return refuse_in_demo(_("That's as many tools as the demo holds."), status: :unprocessable_entity)
    end

    @tool = current_user.owned_tools.build(tool_params)
    @tool.name = @tool.tool_type.human_name if !request.format.json? && @tool.name.blank? && @tool.tool_type

    respond_to do |format|
      if @tool.save
        format.html { redirect_to @tool, notice: _("%{name} created successfully.", name: @tool.name) }
        format.json { render :show, status: :created }
      else
        format.json { render json: { errors: @tool.errors.full_messages }, status: :unprocessable_entity }
        # The Add Tool dialog: the form comes back in its place, saying why, and the
        # page it was opened on (the workspace) stays as it was
        # (only from the dialog: /tools/new is a page of its own, whose form isn't that one)
        if params[:dialog].present?
          format.turbo_stream do
            render turbo_stream: turbo_stream.replace("new-tool-form", partial: "tools/new_tool_form", locals: { tool: @tool }),
              status: :unprocessable_entity
          end
        end
        format.html do
          @tool_types = ToolType.enabled.order(:name)
          render :new, status: :unprocessable_entity
        end
      end
    end
  end

  # The settings open in a dialog over the tool. With a tab named (a notification's
  # link to them) they are a page of their own.
  def edit
    @open_tab = params[:tab].presence
    if params[:share_group_id].present?
      group = current_user.sidebar_groups.find_by(id: params[:share_group_id])
      if group
        @selected_tool_ids = group.tools.joins(:collaborators)
          .where(collaborators: { user_id: current_user.id, role: "owner" })
          .where.not(id: @tool.id)
          .pluck(:id)
      end
    end
    redirect_to @tool unless turbo_frame_request? || params[:tab].present?
  end

  def update
    respond_to do |format|
      if @tool.update(tool_params)
        format.html { redirect_to @tool, notice: _("%{name} updated successfully.", name: @tool.name) }
        format.json { render :show }
      else
        format.html do
          @tool_types = ToolType.enabled.order(:name)
          render :edit, status: :unprocessable_entity
        end
        format.json { render json: { errors: @tool.errors.full_messages }, status: :unprocessable_entity }
      end
    end
  end

  def destroy
    tool_id = @tool.id
    name = @tool.name
    recipients = @tool.collaborators.includes(:user).where.not(user_id: current_user.id).map(&:user)
    @tool.soft_delete!
    Tool.notify_deleted(tool_id: tool_id, tool_name: name, recipients: recipients, deleted_by: current_user)
    offer_undo(tool_restoration_path(@tool), method: :post)
    redirect_to root_path, notice: _("%{name} moved to trash.", name: name)
  end

  private

  def set_tool
    @tool = Tool.active.find(params[:id])
  end

  # API clients name the tool type by its slug ("boards", "todos", ...). The type
  # is settled at creation: a board whose type changed later would leave its
  # columns and cards behind an address that no longer serves them.
  def tool_params
    return params.require(:tool).permit(:name) if action_name == "update"

    params.require(:tool).permit(:name, :tool_type_id).tap do |permitted|
      if params[:tool][:tool_type].present?
        permitted[:tool_type_id] = ToolType.enabled.find_by(slug: params[:tool][:tool_type])&.id
      elsif permitted[:tool_type_id].present?
        permitted[:tool_type_id] = ToolType.enabled.find_by(id: permitted[:tool_type_id])&.id
      end
    end
  end

  def redirect_to_tool_interface
    case @tool.tool_type.slug
    when "mail"
      if @tool.collaborators.find_by(user: current_user)&.mail_view == "board"
        redirect_to tool_mails_board_path(@tool)
      else
        redirect_to tool_mails_path(@tool)
      end
    when "boards"
      redirect_to tool_board_path(@tool)
    when "files"
      redirect_to tool_files_path(@tool)
    when "chat"
      redirect_to tool_chat_path(@tool)
    when "docs"
      redirect_to tool_docs_path(@tool)
    when "calendar"
      redirect_to tool_calendar_path(@tool)
    when "room"
      redirect_to tool_room_path(@tool)
    when "todos"
      redirect_to tool_todo_path(@tool)
    else
      redirect_to root_path
    end
  end
end
