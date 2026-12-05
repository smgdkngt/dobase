# frozen_string_literal: true

module Tools
  module Mails
    class FolderRenamesController < ApplicationController
      include ToolScoped
      include FolderValidation

      restrict_in_demo only: :create

      def create
        unless @tool.mail_account
          redirect_to new_tool_mails_account_path(@tool), alert: _("Please configure your mail account first.")
          return
        end

        folder = params[:folder].to_s
        new_name = params[:new_name].to_s.strip

        if @tool.mail_account.system_folder?(folder)
          redirect_to tool_mails_path(@tool), alert: _("System folders cannot be renamed.")
          return
        end

        unless @tool.mail_account.manageable_custom_folder?(folder)
          redirect_to tool_mails_path(@tool), alert: _("Folder not found.")
          return
        end

        unless valid_folder_name?(new_name) && !@tool.mail_account.system_folder?(new_name)
          redirect_to tool_mails_path(@tool, folder: folder), alert: _("Invalid folder name.")
          return
        end

        renamed = ImapSyncService.new(@tool.mail_account).rename_folder(folder, new_name)
        redirect_to tool_mails_path(@tool, folder: renamed), notice: _("Folder renamed to \"%{folder_name}\".", folder_name: new_name)
      rescue StandardError => e
        redirect_to tool_mails_path(@tool, folder: folder), alert: _("Could not rename folder: %{message}", message: e.message)
      end
    end
  end
end
