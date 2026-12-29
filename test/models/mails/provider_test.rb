# frozen_string_literal: true

require "test_helper"

module Mails
  class ProviderTest < ActiveSupport::TestCase
    test "knows the domains where anyone can have an address from a company's own" do
      %w[gmail.com icloud.com Outlook.com yahoo.com yahoo.co.uk yahoo.com.br live.nl gmx.net ziggo.nl proton.me].each { |domain| assert Provider.open_to_anyone?(domain), domain }
      [ "example.com", "mail.example.com", "yahoo.example.com", "live.example", "notgmail.com", "", nil ].each { |domain| assert_not Provider.open_to_anyone?(domain), domain.inspect }
    end
  end
end
