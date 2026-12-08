# frozen_string_literal: true

module Docs
  class Read < ApplicationRecord
    self.table_name = "docs_reads"

    belongs_to :user
    belongs_to :document, class_name: "Docs::Document"

    def self.record(user, document, at: Time.current)
      upsert({ user_id: user.id, document_id: document.id, read_at: at }, unique_by: %i[user_id document_id])
    end

    def self.changed_ids(user, documents)
      documents = documents.to_a
      return Set.new if documents.empty?

      read_at = where(user:, document_id: documents.map(&:id)).pluck(:document_id, :read_at).to_h
      counted_from = Collaborator.news_counted_from(user, documents.map(&:tool_id).uniq)

      documents.select do |document|
        since = read_at[document.id] || counted_from[document.tool_id]
        since && document.edited_by_someone_else?(user) && document.edited_at > since
      end.to_set(&:id)
    end
  end
end
