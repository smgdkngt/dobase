# frozen_string_literal: true

module Docs
  # Fills in preview, preview_html, search_title, search_text, and word_count for
  # documents saved before those columns existed. Safe to run repeatedly: skips
  # rows that are already filled and does nothing once all documents are done.
  class BackfillPreviewsJob < ApplicationJob
    queue_as :default

    BATCH_SIZE = 100
    UNFILLED_CONDITION = "preview IS NULL OR preview_html IS NULL OR search_title IS NULL OR search_text IS NULL"

    def perform(batch_size: BATCH_SIZE)
      Docs::Document.where(UNFILLED_CONDITION)
        .with_rich_text_content
        .find_in_batches(batch_size: batch_size) do |batch|
          batch.each do |document|
            document.refresh_preview
            document.refresh_search_title

            Docs::Document.where(id: document.id).where(UNFILLED_CONDITION).update_all(
              preview: document[:preview],
              preview_html: document[:preview_html],
              search_title: document[:search_title],
              search_text: document[:search_text],
              word_count: document.word_count
            )
          end
        end
    end
  end
end
