# frozen_string_literal: true

module Tools
  module Files
    class RestorationsController < ApplicationController
      include ToolScoped

      def create
        folders = @tool.file_folders.trashed.where(id: params[:folder_ids]).order(depth: :asc).to_a
        files = @tool.file_items.trashed.where(id: params[:file_ids]).to_a
        if folders.none? && files.none?
          redirect_back_or_to tool_files_path(@tool), alert: _("That can't be undone any more.")
          return
        end

        ActiveRecord::Base.transaction do
          folders.each { |folder| folder.reload.restore! }
          files.each { |file| file.reload.restore! }
        end

        redirect_back_or_to tool_files_path(@tool), notice: _("Undone.")
      end
    end
  end
end
