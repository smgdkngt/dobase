# frozen_string_literal: true

module Tools
  module Files
    class ItemsController < ApplicationController
      include ToolScoped

      allow_access_tokens
      # API clients send name and folder_id at the top level; the web sends them under file.
      wrap_parameters :file, include: %i[name folder_id]
      before_action :set_file

      def show
        @presence_context = "file:#{@file.id}"
        current_user.read_notifications_about!(records: [ @file ]) if request.format.html?

        respond_to do |format|
          format.html do
            @sort = params[:sort].presence || cookies[:files_sort]
            @sort = @sort.presence_in(::Files::Item::SORT_FIELDS) || "name"
            @dir = params[:dir].presence || (cookies[:files_dir] if params[:sort].blank?)
            @dir = @dir.presence_in(::Files::Item::SORT_DIRECTIONS) || ::Files::Item::DEFAULT_SORT_DIRECTIONS.fetch(@sort)

            sibling_ids = (@file.folder&.files&.active || @tool.file_items.active.roots).sorted(@sort, @dir).pluck(:id)
            index = sibling_ids.index(@file.id)
            @previous_file = index&.positive? ? @tool.file_items.active.find_by(id: sibling_ids[index - 1]) : nil
            @next_file = index && index + 1 < sibling_ids.size ? @tool.file_items.active.find_by(id: sibling_ids[index + 1]) : nil
          end
          format.json
        end
      end

      def update
        if @file.update(file_params.merge(updated_by: current_user))
          render :show, formats: :json
        else
          render json: { errors: @file.errors.full_messages }, status: :unprocessable_entity
        end
      end

      def destroy
        folder_id = @file.folder_id
        @file.trash!

        respond_to do |format|
          format.html do
            offer_undo(tool_files_item_restoration_path(@tool, @file), method: :post)
            redirect_to tool_files_path(@tool, folder_id: folder_id), notice: _("File moved to trash.")
          end
          format.json { head :no_content }
        end
      end

      private

      def set_file
        @file = @tool.file_items.active.find(params[:id])
      end

      # A file can only move into a folder of this tool. A blank folder_id is the top level.
      def file_params
        params.require(:file).permit(:name, :folder_id).tap do |permitted|
          permitted[:folder_id] = @tool.file_folders.active.find(permitted[:folder_id]).id if permitted[:folder_id].present?
        end
      end
    end
  end
end
