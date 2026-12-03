# frozen_string_literal: true

class PurgeSessionsJob < ApplicationJob
  queue_as :default

  def perform
    Session.purge
  end
end
