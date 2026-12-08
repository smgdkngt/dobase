# frozen_string_literal: true

module Tools
  module Files
    class PanesController < ApplicationController
      include ToolScoped

      allow_access_tokens

      FOLDER_ENTRIES = 50

      def show
        if params[:folder_id].present?
          @folder = @tool.file_folders.active.find(params[:folder_id])
          @children = @folder.children.active.sorted("name").includes(:share).limit(FOLDER_ENTRIES).to_a
          @files = @folder.files.active.sorted("name").includes(:created_by, :share, file_attachment: :blob).limit(FOLDER_ENTRIES).to_a
          @file_count = @folder.files.active.count
          @folder_count = @folder.children.active.count
        else
          @file = @tool.file_items.active.includes(:created_by, :share).find(params[:file_id])
        end
      end
    end
  end
end
