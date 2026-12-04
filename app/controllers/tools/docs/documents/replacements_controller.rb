# frozen_string_literal: true

module Tools
  module Docs
    module Documents
      class ReplacementsController < ApplicationController
        include ToolScoped
        include DocumentEditing

        allow_access_tokens
        wrap_parameters false

        before_action :set_document
        before_action :refuse_while_someone_else_is_editing
        before_action :check_if_updated_at

        def create
          unless params.key?(:with)
            render json: { error: "Replacement text (with) is required" }, status: :unprocessable_entity
            return
          end

          content_format = params[:content_format].presence || "text"
          unless %w[text markdown].include?(content_format.to_s)
            raise InvalidFormatError, "Invalid format #{content_format.to_s.inspect}; use text or markdown"
          end

          @document.content = @document.replace_content(replace: params[:replace].to_s, with: params[:with].to_s, format: content_format)
          unless @document.edited?
            announce_no_change
            render "tools/docs/documents/show", formats: :json
            return
          end

          @document.updated_by = current_user
          @document.last_edited_at = Time.current

          if @document.save
            finish_document_write
            render "tools/docs/documents/show", formats: :json
          else
            render json: { errors: @document.errors.full_messages }, status: :unprocessable_entity
          end
        rescue ::Docs::Document::ReplacementError => e
          render json: { error: e.message }, status: :unprocessable_entity
        end

        private

        def set_document
          @document = @tool.documents.active.find(params[:document_id])
        end
      end
    end
  end
end
