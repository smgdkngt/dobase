# frozen_string_literal: true

module Tools
  module Docs
    module Documents
      class PurgesController < ApplicationController
        include ToolScoped

        before_action :set_document

        def destroy
          @document.destroy!
          redirect_to tool_docs_trash_path(@tool), notice: _("Document permanently deleted.")
        end

        private

        def set_document
          @document = @tool.documents.trashed.find(params[:document_id])
        end
      end
    end
  end
end
