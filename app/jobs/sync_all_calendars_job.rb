# frozen_string_literal: true

class SyncAllCalendarsJob < ApplicationJob
  queue_as :default
  skip_in_demo

  def perform
    Calendars::Account.joins(:tool).merge(Tool.active).where.not(provider: "local").find_each do |account|
      account.tell_owners_of_stall
      next if account.waiting_after_refused_login?

      SyncCalendarsJob.perform_later(account.id)
    end
  end
end
