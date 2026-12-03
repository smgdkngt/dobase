# frozen_string_literal: true

module Tools
  module Files
    class TrashesController < ApplicationController
      include ToolScoped

      allow_access_tokens only: :show

      def show
        @folders = @tool.file_folders.trashed_roots.order(trashed_at: :desc, id: :desc).includes(:parent, :share)
        @files = @tool.file_items.trashed_roots.order(trashed_at: :desc, id: :desc).includes(:folder, :share, :created_by, file_attachment: { blob: :variant_records })

        respond_to do |format|
          format.html
          format.json
        end
      end

      def destroy
        @tool.file_folders.trashed.order(depth: :asc, id: :asc).each do |folder|
          folder.destroy if ::Files::Folder.exists?(folder.id)
        end
        @tool.file_items.trashed.find_each(&:destroy)

        redirect_to tool_files_trash_path(@tool), notice: _("Trash emptied.")
      end
    end
  end
end
