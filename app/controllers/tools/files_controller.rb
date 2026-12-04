# frozen_string_literal: true

module Tools
  class FilesController < ApplicationController
    include ToolScoped

    allow_access_tokens
    before_action :set_folder, only: :show

    def show
      @folders = current_folders.ordered.includes(:share)
      # Thumbnails need the attachment, the blob and the variant record of each file
      @files = current_files.ordered.includes(:share, file_attachment: { blob: :variant_records })

      respond_to do |format|
        format.html do
          @trash_count = @tool.file_folders.trashed_roots.count + @tool.file_items.trashed_roots.count
          @ancestors = @folder&.breadcrumbs || []
          @folder_tree = ::Files::Folder.tree_for(@tool)
          @view_mode = params[:view].presence_in(%w[grid list]) || cookies[:files_view] || "grid"
          # The gallery's large view / slideshow steps through these, in the same order as the grid
          @images = @files.select(&:image?)

          # Save preference to cookie if changed via URL param
          if params[:view].present? && params[:view] != cookies[:files_view]
            cookies[:files_view] = { value: params[:view], expires: 1.year.from_now }
          end
        end
        format.json
      end
    end

    private

    def set_folder
      @folder = @tool.file_folders.active.find(params[:folder_id]) if params[:folder_id].present?
    end

    def current_folders
      @folder ? @folder.children.active : @tool.file_folders.active.roots
    end

    def current_files
      @folder ? @folder.files.active : @tool.file_items.active.roots
    end
  end
end
