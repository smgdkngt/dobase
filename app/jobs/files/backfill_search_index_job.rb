# frozen_string_literal: true

module Files
  # Indexes the text of attached searchable files whose file_search row is
  # missing or still has an empty body (files saved before the index existed).
  # Safe to run repeatedly: skips rows that already have a body and stops
  # costing work once existing files are indexed.
  class BackfillSearchIndexJob < ApplicationJob
    queue_as :default

    BATCH_SIZE = 100

    def perform(batch_size: BATCH_SIZE)
      unindexed_items.find_in_batches(batch_size: batch_size) do |batch|
        batch.each do |item|
          next unless item.preview&.searchable?

          SearchIndex.write(item)
        end
      end
    end

    private

    def unindexed_items
      Files::Item
        .joins(:file_attachment)
        .where("NOT EXISTS (SELECT 1 FROM file_search WHERE file_search.rowid = file_items.id AND file_search.body != '')")
        .includes(:folder, file_attachment: :blob)
    end
  end
end
