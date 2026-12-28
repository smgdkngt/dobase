# frozen_string_literal: true

# Tests run without a cache; this is for what keeps something in it
module CacheTestHelper
  def with_a_cache
    previous, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
    yield
  ensure
    Rails.cache = previous
  end
end
