# frozen_string_literal: true

require "test_helper"
require "test_helpers/moved_element_retry"

class MovedElementRetryTest < ActiveSupport::TestCase
  Driver = Struct.new(:wait, :invalid_element_errors) { alias_method :wait?, :wait }
  Session = Struct.new(:driver, :synchronized, :config) { def raise_server_error! = nil }
  Options = Struct.new(:default_max_wait_time, :default_retry_interval, :automatic_reload)

  setup do
    @node = Capybara::Node::Base.new(Session.new(Driver.new(true, []), false, Options.new(1, 0.01, false)), nil)
    @tries = 0
  end

  test "an element Chrome says is no longer in the document is looked for again" do
    found = @node.synchronize { failing_once("Node with given id does not belong to the document") }

    assert_equal [ :found, 2 ], [ found, @tries ]
  end

  test "another unknown error fails at once" do
    assert_raises(Selenium::WebDriver::Error::UnknownError) { @node.synchronize { failing_once("net::ERR_CONNECTION_REFUSED") } }
    assert_equal 1, @tries
  end

  private

  def failing_once(message)
    @tries += 1
    raise Selenium::WebDriver::Error::UnknownError, message if @tries == 1

    :found
  end
end
