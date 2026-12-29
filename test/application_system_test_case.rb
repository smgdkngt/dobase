require "test_helper"
require "test_helpers/chrome_storage_reset"
require "test_helpers/moved_element_retry"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  # A browser test waits for what it asks about. Two seconds is enough on an idle
  # machine and not on a busy one, where the whole suite (and everything else) runs.
  Capybara.default_max_wait_time = 5

  # A worker here is a Chrome and an app server, which keep about two processors busy. A
  # worker per processor starves the browsers: on a machine of twenty, pages went seconds
  # without drawing a frame, and Turbo, which draws a visit on the next frame, left the page
  # as it was (Send went out and its conversation never showed, 2026-11-15). Half the
  # processors, never fewer than four. PARALLEL_WORKERS still decides when it is set.
  parallelize(workers: [ (Concurrent.available_processor_count || Concurrent.processor_count).floor / 2, 4 ].max)

  # Every worker looks for its port in a hundred of its own. Left to itself Capybara asks the
  # system for a free one, lets go of it and binds it a moment later, so two workers starting
  # together can end up with the same port. The second then takes the first one's server for its
  # own (they are forks, so even the app's object_id is the same) and tests against its database.
  # Where in its hundred it starts differs per run (the workers' parent), for two runs at once.
  parallelize_setup do |worker|
    first = 20_000 + (worker * 100)
    Capybara.server_port = (first...(first + 100)).to_a.rotate(Process.ppid % 100).find do |port|
      TCPServer.new(Capybara.server_host || "127.0.0.1", port).close || true
    rescue Errno::EADDRINUSE
      false
    end
  end

  # Chrome warns that the fixtures' password, "password", was found in a data breach. After the
  # first sign-in in a new browser, that warning takes the keyboard and keys never reach the page.
  driven_by :selenium, using: :headless_chrome, screen_size: [ 1400, 1400 ] do |options|
    options.add_preference("profile.password_manager_leak_detection", false)
    # A Linux that restricts user namespaces doesn't let Chrome make its sandbox
    options.add_argument("--no-sandbox") if ENV["NO_SANDBOX"]
  end

  # The browser is in UTC, as the fixtures' people are, wherever the machine is: a
  # browser somewhere else is offered its zone on every page (shared/time_zone_notice)
  # Every test starts at the window size above: a test that tries a phone's width and
  # fails (or forgets) before putting it back would leave the next test on a phone
  setup do
    window = page.driver.browser.manage.window
    window.resize_to(1400, 1400) unless window.size.width == 1400 && window.size.height == 1400
  end

  setup do
    use_browser_time_zone("UTC")
    @sessions_in_utc = [ Capybara.session_name ]
  end

  # A second person's browser (using_session) is put in UTC too, the first time
  def using_session(name, &block)
    super(name) do
      unless @sessions_in_utc.include?(name)
        use_browser_time_zone("UTC")
        @sessions_in_utc << name
      end
      block.call
    end
  end

  # The app server runs in this process, so the sockets of the last test outlive
  # it: the browser is torn down by loading a blank page, which leaves them to
  # time out rather than unsubscribe. One closing halfway through the next test
  # says its person left while they are on the page. So they are closed first,
  # and the per-process tab counts start from zero.
  setup do
    ActionCable.server.connections.dup.each(&:close)
    # (not by the clock on the wall: a test can have stopped it)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
    sleep 0.05 until ActionCable.server.connections.empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

    ChatPresence.reset!
    ToolPresence.reset!
    DocumentPresence.reset!
  end

  private

  # The zone the browser says it is in (Intl), for this tab until it is set again.
  # Chrome refuses a second override while one is on, so the one before goes first.
  def use_browser_time_zone(zone)
    browser = page.driver.browser
    begin
      browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: "")
    rescue Selenium::WebDriver::Error::WebDriverError
      # none was on
    end
    browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: zone)
  end

  # Controllers register asynchronously after Turbo has loaded the page (each one is a
  # separate module import), so on a slow machine a click can land before its action is
  # wired up. Wait until the controller is connected on the first matching element.
  def wait_for_stimulus(identifier, selector = "[data-controller~='#{identifier}']")
    page.document.synchronize(10) do
      connected = page.evaluate_script(<<~JS)
        (() => {
          const element = document.querySelector(#{selector.to_json})
          return Boolean(element && window.Stimulus?.getControllerForElementAndIdentifier(element, #{identifier.to_json}))
        })()
      JS
      raise Capybara::ExpectationNotMet, "Stimulus controller #{identifier} isn't connected on #{selector}" unless connected
    end
  end

  # Listening, not only drawn: what is announced before that is not heard
  def wait_until_listening(selector = "main")
    wait_for_stimulus "live", selector
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "The page isn't listening to its tool yet" unless page.evaluate_script(
        "Stimulus.getControllerForElementAndIdentifier(document.querySelector(#{selector.to_json}), 'presence')?.listening === true")
    end
  end

  # Wait for Turbo to finish navigating/submitting before proceeding.
  # Uses aria-busy (set by Turbo) and custom data attributes (set in application.js).
  # See: https://island94.org/2026/03/a-bulletproof-wait_for_turbo-test-helper
  def wait_for_turbo
    return if Capybara.current_driver == :rack_test

    page.assert_no_selector(
      "html[aria-busy], form[aria-busy], turbo-frame[aria-busy], html[data-turbo-not-loaded], html[data-turbo-loading], html[data-turbo-preview]",
      visible: :all
    )
  end

  # The first sign-in of a run can take a while on a busy machine
  # Every tool as a page of its own, with the sidebar, in a wide window: nobody gets
  # that outside these tests (a wide window works in the workspace), and it is what
  # they are about. The cookie asks for it, in the test environment only
  # (ApplicationController#workspace_wanted?). The workspace tests go to the
  # workspace themselves.
  def sign_in_as(user)
    visit new_session_path
    page.driver.browser.manage.add_cookie(name: "workspace", value: "off")
    # A page the test before left can still be going somewhere when this one is drawn, and
    # draw the form again over what was typed: the form went off empty and came back
    # (CI, 2026-11-03), and once more when it was filled in again (CI, 2026-12-01 and
    # 2026-12-03). Each new try starts from a page of its own.
    3.times do |attempt|
      visit new_session_path if attempt.positive?
      submit_sign_in(user) if page.has_button?("Sign In", wait: 5)
      break if page.has_selector?(".sidebar", wait: 10)
    end
    assert_selector ".sidebar", wait: 5
    # What a test before this one left in the browser (the tiles of a workspace, where
    # the arrow keys were) is not this test's: a page that is left writes it down as
    # it goes, which can be after the browser was wiped
    page.execute_script("try { localStorage.clear(); sessionStorage.clear() } catch (error) {}")
  end

  def submit_sign_in(user)
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_on "Sign In"
  end

  # Poll database until condition is met (replaces fragile sleep + assert)
  def assert_db_change(condition, timeout: 5)
    deadline = Time.now + timeout
    until condition.call
      raise "Database condition not met within #{timeout}s" if Time.now > deadline
      sleep 0.2
    end
  end
end
