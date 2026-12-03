# frozen_string_literal: true

module Tools
  module Docs
    class TrashesController < ApplicationController
      include ToolScoped

      allow_access_tokens only: :show

      def show
        @documents = @tool.documents.recently_trashed.with_rich_text_content.includes(:updated_by)

        respond_to do |format|
          format.html
          format.json
        end
      end

      def destroy
        @tool.documents.trashed.find_each(&:destroy)
        redirect_to tool_docs_trash_path(@tool), notice: _("Trash emptied.")
      end
    end
  end
end
