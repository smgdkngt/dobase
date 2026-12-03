# frozen_string_literal: true

module Tools
  module Files
    module Folders
      class PurgesController < ApplicationController
        include ToolScoped

        before_action :set_folder

        def destroy
          @folder.destroy!
          redirect_to tool_files_trash_path(@tool), notice: _("Folder permanently deleted.")
        end

        private

        def set_folder
          @folder = @tool.file_folders.trashed.find(params[:folder_id])
        end
      end
    end
  end
end
