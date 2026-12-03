# frozen_string_literal: true

module Tools
  module Files
    module Folders
      class RestorationsController < ApplicationController
        include ToolScoped

        allow_access_tokens
        before_action :set_folder

        def create
          @folder.restore!

          respond_to do |format|
            format.html { redirect_back_or_to tool_files_path(@tool, folder_id: @folder.parent_id), notice: _("Folder restored.") }
            format.json { render "tools/files/folders/show" }
          end
        end

        private

        def set_folder
          @folder = @tool.file_folders.trashed.find(params[:folder_id])
        end
      end
    end
  end
end
