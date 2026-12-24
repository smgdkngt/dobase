# frozen_string_literal: true

require "capybara"
require "selenium-webdriver"

# An element that was drawn again between being found and being looked at is a stale
# element, and Capybara looks for it again. Now and then Chrome says the same as an
# unknown error ("Node with given id does not belong to the document"), which Capybara
# lets fail the test (a calendar redrawing itself on CI, 24 December 2026). That one
# message counts as a stale element here; any other unknown error still fails.
module MovedElementRetry
  MESSAGE = "does not belong to the document"

  protected

  def catch_error?(error, errors = nil)
    super || (error.is_a?(Selenium::WebDriver::Error::UnknownError) && error.message.include?(MESSAGE))
  end
end

Capybara::Node::Base.prepend(MovedElementRetry)
