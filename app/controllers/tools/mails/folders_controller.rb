# frozen_string_literal: true

module Tools
  module Mails
    class FoldersController < ApplicationController
      include ToolScoped
      include FolderValidation

      allow_access_tokens
      restrict_in_demo only: :create

      # POST /tools/:tool_id/mails/folder
      def create
        unless @tool.mail_account
          respond_to do |format|
            format.html { redirect_to new_tool_mails_account_path(@tool), alert: _("Please configure your mail account first.") }
            format.json { render json: { error: "Mail account not configured" }, status: :not_found }
          end
          return
        end

        folder_name = params[:folder_name].to_s.strip

        unless valid_folder_name?(folder_name)
          respond_to do |format|
            format.html { redirect_to tool_mails_path(@tool), alert: _("Invalid folder name.") }
            format.json { render json: { errors: [ "Invalid folder name" ] }, status: :unprocessable_entity }
          end
          return
        end

        created = ImapSyncService.new(@tool.mail_account).create_folder(folder_name)
        respond_to do |format|
          format.html { redirect_to tool_mails_path(@tool, folder: created), notice: _("Folder \"%{folder_name}\" created.", folder_name: folder_name) }
          format.json { render json: { folder: created, name: helpers.mail_folder_name(created) }, status: :created }
        end
      rescue StandardError => e
        respond_to do |format|
          format.html { redirect_to tool_mails_path(@tool), alert: _("Could not create folder: %{message}", message: e.message) }
          format.json { render json: { error: e.message }, status: :unprocessable_entity }
        end
      end
    end
  end
end
