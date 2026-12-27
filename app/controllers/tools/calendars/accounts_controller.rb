# frozen_string_literal: true

module Tools
  module Calendars
    class AccountsController < ApplicationController
      include ToolAuthorization

      before_action :set_tool
      before_action -> { authorize_tool_owner!(@tool) }
      before_action :set_calendar_account, only: %i[edit update]
      before_action :keep_existing_account, only: %i[new create]
      # A local calendar stays in the app, so the demo keeps it
      restrict_in_demo only: %i[create update], unless: :local_calendar?

      def new
        @calendar_account = ::Calendars::Account.new(tool: @tool)
      end

      def create
        @calendar_account = ::Calendars::Account.new(calendar_account_params.merge(tool: @tool))

        if @calendar_account.local?
          create_local_account
        else
          create_caldav_account
        end
      end

      def edit
      end

      def update
        if @calendar_account.update(calendar_account_params)
          # New connection settings may be what a failed sync was waiting for
          if !@calendar_account.local? && @calendar_account.saved_changes.keys.intersect?(::Calendars::Account::CONNECTION_SETTINGS)
            @calendar_account.mark_syncing!
            SyncCalendarsJob.perform_later(@calendar_account.id, discover: true)
          end
          redirect_to tool_calendar_path(@tool), notice: _("Calendar account updated successfully.")
        else
          render :edit, status: :unprocessable_entity
        end
      end

      private

      def set_tool
        @tool = Tool.find_by(id: params[:tool_id])
        redirect_to root_path, alert: _("Tool not found.") unless @tool
      end

      def set_calendar_account
        @calendar_account = @tool.calendar_account
        redirect_to @tool, alert: _("No calendar account configured.") unless @calendar_account
      end

      # Setting up is for a tool without an account. One that has it is changed in the tool's
      # settings: a new one in its place would take all of its appointments along. That is also
      # why it isn't `@tool.build_calendar_account`, which deletes the old one without a save.
      def keep_existing_account
        redirect_to edit_tool_path(@tool, tab: "calendar") if @tool.calendar_account
      end

      def calendar_account_params
        params.require(:calendars_account).permit(
          :provider,
          :caldav_url,
          :username,
          :password,
          calendars_attributes: [ :id, :name, :color, :enabled ]
        )
      end

      def local_calendar?
        provider = params.dig(:calendars_account, :provider)
        @calendar_account ? @calendar_account.local? && provider.in?([ nil, "local" ]) : provider == "local"
      end

      def create_local_account
        @calendar_account.sync_status = "synced"

        # Create the account and its default calendar together, so a failure can't leave an account without one
        saved = @calendar_account.transaction do
          @calendar_account.save && @calendar_account.calendars.create!(
            name: @tool.name,
            color: "#3b82f6",
            enabled: true,
            is_default: true,
            position: 0
          )
        end

        if saved
          redirect_to tool_calendar_path(@tool), notice: _("Calendar created successfully.")
        else
          render :new, status: :unprocessable_entity
        end
      end

      def create_caldav_account
        if @calendar_account.save
          SyncCalendarsJob.perform_later(@calendar_account.id, discover: true)
          redirect_to tool_calendar_path(@tool), notice: _("Calendar account connected successfully.")
        else
          render :new, status: :unprocessable_entity
        end
      end
    end
  end
end
