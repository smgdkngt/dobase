# frozen_string_literal: true

# Tests run without a cache; this is for what keeps something in it
module CacheTestHelper
  # As in production, what is read once is remembered for the length of a request
  # (with_local_cache, which a test puts around the request itself)
  class Store < ActiveSupport::Cache::FileStore
    prepend ActiveSupport::Cache::Strategy::LocalCache
  end

  def with_a_cache
    previous = Rails.cache
    Dir.mktmpdir do |dir|
      Rails.cache = Store.new(dir)
      yield
    end
  ensure
    Rails.cache = previous
  end
end
