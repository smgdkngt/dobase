#!/usr/bin/env ruby
# frozen_string_literal: true

# Opens pages of a local server in headless Chrome, signed in, and takes a picture of each
# at a desktop's and a phone's size. Says which pages didn't answer or had script errors.
#
#   ruby .claude/skills/verify/look.rb                       # the main screens
#   ruby .claude/skills/verify/look.rb Mail /profile/edit    # a tool by its name, or a path
#   ruby .claude/skills/verify/look.rb --phone Mail          # one size only (or --desktop)
#   ruby .claude/skills/verify/look.rb --steps tmp/steps.rb Mail
#
# A steps file is Ruby that runs on each page before its picture, with `browser` (Selenium),
# `click("text or CSS")`, `fill("CSS", "text")`, `see("text")` and `size` (:desktop, :phone).
# Pictures go to tmp/verify, those after steps as <page>-<size>-steps.png. PORT is the server's (3010). Only pages on localhost are opened.
# It signs in as Sophie (VERIFY_EMAIL, VERIFY_PASSWORD for someone else) and leaves that person's
# workspace with one tile.

require_relative "../../../config/boot"
require "fileutils"
require "json"
require "net/http"
require "optparse"
require "selenium-webdriver"
require "tmpdir"

ROOT = File.expand_path("../../..", __dir__)
OUT = File.join(ROOT, "tmp/verify")
BASE = "http://localhost:#{Integer(ENV.fetch("PORT", "3010"))}"
SIZES = { desktop: [ 1400, 900 ], phone: [ 390, 844 ] }.freeze
MAIN = [ "Mail", "Product Launch", "Team Chat", "Launch Tasks", "Launch Docs", "Team Files", "Calendar" ].freeze

class Look
  attr_reader :browser, :size

  def initialize(size, steps)
    @size = size
    @steps = steps
    @browser = Selenium::WebDriver.for(:chrome, options:, **service)
    width, height = SIZES.fetch(size)
    browser.manage.window.resize_to(width, height)
    browser.execute_cdp("Emulation.setDeviceMetricsOverride", width:, height:, deviceScaleFactor: 1, mobile: size == :phone)
    browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true) if size == :phone
    # The example people are in UTC: a browser elsewhere is offered its own time zone on every page
    browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: "UTC")
  end

  def sign_in
    browser.get("#{BASE}/session/new")
    fill("input[name=email_address]", ENV.fetch("VERIFY_EMAIL", "sophie@moonshot-snacks.com"))
    fill("input[name=password]", ENV.fetch("VERIFY_PASSWORD", "password123"))
    browser.find_element(css: "input[name=password]").submit
    wait("signing in") { !browser.current_url.include?("/session") }
    settle
    @tools = browser.execute_script(<<~JS)
      return Object.fromEntries([ ...document.querySelectorAll("a[href*='/tools/']") ].map(link =>
        [ (link.querySelector("[class*=name]") || link).textContent.trim(), new URL(link.href).pathname ]))
    JS
  end

  def picture(page)
    address = page.start_with?("/") ? page : tool(page)
    if size == :desktop && address.match?(%r{\A/tools/\d+})
      only_tile(address)
      address = "/workspace"
    end
    browser.logs.get(:browser)
    browser.get("#{BASE}#{address}")
    settle
    instance_eval(File.read(@steps), @steps) if @steps
    settle
    file = File.join(OUT, "#{page.downcase.gsub(/[^a-z0-9]+/, "-").delete_prefix("-")}-#{size}#{"-steps" if @steps}.png")
    browser.save_screenshot(file)
    problems = browser.logs.get(:browser).select { |entry| entry.level == "SEVERE" }.map(&:message)
    problems << "an error page" if browser.title.match?(/exception|error|not found/i)
    puts "#{problems.empty? ? "ok  " : "LOOK"} #{page} (#{size}) #{browser.current_url.delete_prefix(BASE)} -> #{file.delete_prefix("#{ROOT}/")}"
    problems.each { |problem| puts "       #{problem[0, 300]}" }
    problems.empty?
  end

  def click(what)
    element = wait("something to click: #{what}") { visible(what) }
    browser.execute_script("arguments[0].scrollIntoView({ block: 'nearest' })", element)
    element.click
    settle
  end

  def fill(css, text)
    field = wait("the field #{css}") { browser.find_elements(css:).find(&:displayed?) }
    field.clear
    field.send_keys(text)
  end

  def see(text)
    wait("the text #{text.inspect}") { browser.find_element(css: "body").text.include?(text) }
  end

  def quit = browser.quit

  private

  # In a wide window a tool is a tile, and the tiles of last time are kept: this one alone
  def only_tile(address)
    # From a page that isn't the workspace, which would be keeping its own tiles meanwhile
    browser.get("#{BASE}/profile/edit")
    answer = browser.execute_async_script(<<~JS, address)
      const [ url, done ] = arguments
      const state = { desk: 1, desks: { 1: { tree: { tile: "verify1" }, focus: "verify1", alone: false, name: "" } }, tiles: { verify1: { url, title: "" } } }
      const headers = { "Accept": "application/json", "Content-Type": "application/json", "X-CSRF-Token": document.querySelector("meta[name=csrf-token]")?.content }
      fetch("/workspace", { headers }).then(answer => answer.json()).then(({ revision }) =>
        fetch("/workspace", { method: "PATCH", headers, body: JSON.stringify({ state, revision }) })).then(answer => {
          localStorage.clear()
          localStorage.setItem("dobase:workspace:hint", "seen")
          done(answer.status)
        }).catch(error => done(String(error)))
    JS
    abort "The workspace didn't take the page #{address}: #{answer}" unless answer == 200
  end

  # What is clicked is a button or link by its words or label, else a CSS selector
  def visible(what)
    named = browser.find_elements(css: "button, a, [role=button], summary, label").find do |element|
      [ element.text.strip, element.attribute("aria-label"), element.attribute("title") ].include?(what) && element.displayed?
    end
    named || browser.find_elements(css: what).find(&:displayed?)
  rescue Selenium::WebDriver::Error::InvalidSelectorError, Selenium::WebDriver::Error::StaleElementReferenceError
    nil
  end

  def tool(name)
    @tools[name] || @tools.find { |label, _| label.start_with?(name) }&.last ||
      abort("No tool called #{name}. There are: #{@tools.keys.reject(&:empty?).join(", ")}")
  end

  # A page has come to rest when two pictures half a second apart are the same
  def settle
    # A cursor that blinks in a field would keep them different
    browser.execute_script("document.documentElement.style.caretColor = 'transparent'")
    before = nil
    20.times do
      now = browser.screenshot_as(:base64)
      return if now == before

      before = now
      sleep 0.5
    end
  end

  def wait(what, &)
    Selenium::WebDriver::Wait.new(timeout: 10, message: "Waited 10 seconds for #{what} on #{browser.current_url}").until(&)
  end

  # Google Chrome when it is installed, else the newest Chrome for Testing in Selenium's cache
  def options
    Selenium::WebDriver::Chrome::Options.new(args: %w[--headless=new --hide-scrollbars --lang=en]).tap do |options|
      options.add_argument("--no-sandbox") if ENV["NO_SANDBOX"]
      options.add_option("goog:loggingPrefs", { browser: "ALL" })
      options.add_preference("profile.password_manager_leak_detection", false)
      options.binary = chrome if chrome
    end
  end

  def service
    driver = cached("chromedriver", "chromedriver")
    chrome && driver ? { service: Selenium::WebDriver::Service.chrome(path: driver) } : {}
  end

  def chrome
    cached("chrome", "Google Chrome for Testing") || cached("chrome", "chrome")
  end

  def cached(kind, file)
    Dir.glob(File.expand_path("~/.cache/selenium/#{kind}/*/*/**/#{file}")).select { |path| File.file?(path) }
      .max_by { |path| path[%r{/(\d+(?:\.\d+)+)/}, 1].to_s.split(".").map(&:to_i) }
  end
end

sizes = SIZES.keys
steps = nil
OptionParser.new do |parser|
  parser.on("--phone") { sizes = [ :phone ] }
  parser.on("--desktop") { sizes = [ :desktop ] }
  parser.on("--steps FILE") { |file| steps = File.expand_path(file) }
end.parse!
pages = ARGV.empty? ? MAIN : ARGV

begin
  Net::HTTP.get_response(URI("#{BASE}/up")).value
rescue StandardError => e
  abort "No server on #{BASE} (#{e.class}). Start it first, see SKILL.md."
end

FileUtils.mkdir_p(OUT)
fine = sizes.map do |size|
  look = Look.new(size, steps)
  begin
    look.sign_in
    pages.map { |page| look.picture(page) }.all?
  ensure
    look.quit
  end
end.all?
exit fine ? 0 : 1
