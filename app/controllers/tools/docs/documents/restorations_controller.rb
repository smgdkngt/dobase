# frozen_string_literal: true

module Tools
  module Docs
    module Documents
      class RestorationsController < ApplicationController
        include ToolScoped

        allow_access_tokens
        before_action :set_document

        def create
          @document.restore!

          respond_to do |format|
            format.html { redirect_back_or_to tool_docs_path(@tool), notice: _("Document restored.") }
            format.json { render "tools/docs/documents/show" }
          end
        end

        private

        def set_document
          @document = @tool.documents.trashed.find(params[:document_id])
        end
      end
    end
  end
end
