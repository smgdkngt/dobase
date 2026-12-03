# frozen_string_literal: true

require "test_helper"

class ErrorPagesTest < ActiveSupport::TestCase
  %w[404 422 500].each do |status|
    test "public/#{status}.html matches the app style with logo, theme support, and link home" do
      html = File.read(Rails.root.join("public", "#{status}.html"))
      document = Nokogiri::HTML5(html)

      assert_includes html, "dobase:theme"
      assert_includes html, status
      assert document.at_css("svg[aria-label='Dobase']"), "missing app logo in public/#{status}.html"
      assert document.at_css("a[href='/']"), "missing link back home in public/#{status}.html"
      assert_not_includes html, "application owner"
      assert_not_includes html, "check the logs"
    end
  end
end
