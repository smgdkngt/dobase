# frozen_string_literal: true

module Tools
  module Files
    # Deletes what's selected in the file manager, folders with everything in them.
    # The whole selection goes in one request and one transaction, so a failure
    # doesn't leave it half deleted.
    class DeletionsController < ApplicationController
      include ToolScoped

      def create
        folders = @tool.file_folders.active.where(id: params[:folder_ids]).to_a
        files = @tool.file_items.active.where(id: params[:file_ids]).to_a
        raise ActiveRecord::RecordNotFound if folders.none? && files.none?

        at = Time.current
        ActiveRecord::Base.transaction do
          folders.each { |folder| folder.trash!(at: at) }
          files.each { |file| file.reload.trash!(at: at) }
        end

        total = folders.size + files.size
        if total <= 100
          offer_undo(tool_files_restoration_path(@tool), method: :post, params: {
            folder_ids: folders.map(&:id),
            file_ids: files.map(&:id)
          })
        end

        redirect_back_or_to tool_files_path(@tool), notice: n_("%{count} item moved to trash.", "%{count} items moved to trash.", total)
      end
    end
  end
end
