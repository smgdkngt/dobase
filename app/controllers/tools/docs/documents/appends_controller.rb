# frozen_string_literal: true

module Tools
  module Docs
    module Documents
      class AppendsController < ApplicationController
        include ToolScoped
        include DocumentEditing

        allow_access_tokens
        wrap_parameters false

        before_action :set_document
        before_action :refuse_while_someone_else_is_editing
        before_action :check_if_updated_at

        def create
          html = resolve_rich_text(params[:content].to_s, params[:content_format], document: true)
          if html.blank?
            render json: { error: "Content can't be blank" }, status: :unprocessable_entity
            return
          end

          @document.content = @document.append_html(html)
          @document.updated_by = current_user
          @document.last_edited_at = Time.current

          if @document.save
            finish_document_write
            render "tools/docs/documents/show", formats: :json
          else
            render json: { errors: @document.errors.full_messages }, status: :unprocessable_entity
          end
        end

        private

        def set_document
          @document = @tool.documents.active.find(params[:document_id])
        end
      end
    end
  end
end
