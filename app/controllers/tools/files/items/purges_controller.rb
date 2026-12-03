# frozen_string_literal: true

module Tools
  module Files
    module Items
      class PurgesController < ApplicationController
        include ToolScoped

        before_action :set_file

        def destroy
          @file.destroy!
          redirect_to tool_files_trash_path(@tool), notice: _("File permanently deleted.")
        end

        private

        def set_file
          @file = @tool.file_items.trashed.find(params[:item_id])
        end
      end
    end
  end
end
