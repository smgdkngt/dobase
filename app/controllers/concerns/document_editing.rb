# frozen_string_literal: true

module DocumentEditing
  extend ActiveSupport::Concern

  private

  def refuse_while_someone_else_is_editing
    return unless enforce_external_edit_guards?
    return unless @document.locked? && @document.locked_by_id != current_user.id

    message = "#{@document.locked_by&.name || 'Someone'} is editing this document"
    respond_to do |format|
      format.html { redirect_to tool_docs_document_path(@tool, @document), alert: message }
      format.json { render json: { error: message }, status: :conflict }
    end
  end

  def check_if_updated_at
    raw = if_updated_at_param
    return if raw.blank?

    expected = Time.iso8601(raw.to_s)
    return unless @document.stale_since?(expected)

    render json: { error: "Document was updated since then", updated_at: @document.updated_at }, status: :conflict
  rescue ArgumentError
    render json: { error: "if_updated_at must be an ISO 8601 timestamp" }, status: :unprocessable_entity
  end

  def if_updated_at_param
    params[:if_updated_at].presence || params.dig(:docs_document, :if_updated_at).presence
  end

  def finish_document_write
    @document.reset_shared_copy! if enforce_external_edit_guards?
    @document.broadcast_content_update
  end

  # Writes from outside the browser editor (tokens on DocumentsController, and
  # every request to append/replacement) refuse while someone else has the
  # editor open and reset the shared Yjs copy afterwards.
  def enforce_external_edit_guards?
    true
  end
end
