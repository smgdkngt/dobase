# frozen_string_literal: true

module ChromeStorageReset
  # A page the test left going somewhere can break off the way to the empty page ("aborted by
  # navigation"), which failed a test that was over and well (2026-12-27). It is asked again.
  def reset!
    tries = 0
    begin
      super
    rescue Selenium::WebDriver::Error::WebDriverError => error
      raise unless error.message.include?("aborted by navigation") && (tries += 1) < 3
      retry
    end
  end

  private

  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
    origin = Capybara.current_session.server&.base_url
    super(cmd, **params, origin: origin) if origin
  end
end

Capybara::Selenium::Driver::ChromeDriver.prepend(ChromeStorageReset)
