# frozen_string_literal: true

module Tools
  module Files
    module Items
      class RestorationsController < ApplicationController
        include ToolScoped

        allow_access_tokens
        before_action :set_file

        def create
          @file.restore!

          respond_to do |format|
            format.html { redirect_back_or_to tool_files_path(@tool, folder_id: @file.folder_id), notice: _("File restored.") }
            format.json { render "tools/files/items/show" }
          end
        end

        private

        def set_file
          @file = @tool.file_items.trashed.find(params[:item_id])
        end
      end
    end
  end
end
