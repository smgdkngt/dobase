# frozen_string_literal: true

module Files
  class IndexSearchJob < ApplicationJob
    queue_as :default

    def perform(item_id)
      SearchIndex.write(item_id)
    end
  end
end
