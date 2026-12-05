# frozen_string_literal: true

module Tools
  module Mails
    class FolderDeletionsController < ApplicationController
      include ToolScoped

      restrict_in_demo only: :destroy

      def destroy
        unless @tool.mail_account
          redirect_to new_tool_mails_account_path(@tool), alert: _("Please configure your mail account first.")
          return
        end

        folder = params[:folder].to_s

        if @tool.mail_account.system_folder?(folder)
          redirect_to tool_mails_path(@tool), alert: _("System folders cannot be deleted.")
          return
        end

        unless @tool.mail_account.manageable_custom_folder?(folder)
          redirect_to tool_mails_path(@tool), alert: _("Folder not found.")
          return
        end

        display_name = helpers.mail_folder_name(folder)
        ImapSyncService.new(@tool.mail_account).delete_folder(folder)
        redirect_to tool_mails_path(@tool), notice: _("Folder \"%{folder_name}\" deleted.", folder_name: display_name)
      rescue StandardError => e
        redirect_to tool_mails_path(@tool, folder: folder), alert: _("Could not delete folder: %{message}", message: e.message)
      end
    end
  end
end
