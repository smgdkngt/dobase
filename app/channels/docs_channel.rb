# frozen_string_literal: true

class DocsChannel < ApplicationCable::Channel
  def subscribed
    @tool = Tool.active.find_by(id: params[:tool_id])
    reject and return unless @tool&.accessible_by?(current_user)

    stream_for @tool
  end

  # Who is writing where, for a page that listens from now on: someone can have stopped
  # between the list being drawn and this (the one who comes back from their own document)
  def request_editing
    open_documents = @tool.documents.where(locked_at: Docs::Document::LOCK_TIMEOUT.ago..).includes(:locked_by)
    transmit({ type: "editing", documents: open_documents.map { |document| { document_id: document.id, user_name: document.locked_by&.name } } })
  end
end
