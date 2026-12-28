# frozen_string_literal: true

require "test_helper"
require "sentry/test_helper"

class ErrorReportingTest < ActiveSupport::TestCase
  include Sentry::TestHelper

  test "it stays out of the way when no collector is set" do
    with_env("SENTRY_DSN" => nil) do
      assert_not ErrorReporting.enabled?
      assert_nil ErrorReporting.configure!
    end
  end

  test "a collector's address turns it on" do
    with_env("SENTRY_DSN" => "https://public@errors.example.com/1") do
      assert ErrorReporting.enabled?
    end
  end

  test "the answers Rails gives for a bad request are not reported as faults" do
    assert_includes ErrorReporting::ALREADY_HANDLED, "ActiveRecord::RecordNotFound"
    assert_includes ErrorReporting::ALREADY_HANDLED, "ActionController::InvalidAuthenticityToken"
  end

  test "passwords in a request never reach the collector" do
    event = event_of_a_request
    event.request.data = { "password" => "hunter2", "subject" => "Hi" }

    ErrorReporting.scrub(event)

    assert_equal "[FILTERED]", event.request.data["password"]
    assert_equal "Hi", event.request.data["subject"]
  end

  test "an address with a secret in it never reaches the collector, wherever it is" do
    event = event_of_a_request
    event.transaction = "/s/the-secret/download"
    event.message = "Couldn't open /s/the-secret"
    event.extra = { arguments: [ { url: "https://dobase.example.com/invitations/the-secret/accept" } ] }
    event.contexts = { job: { link: "/passwords/the-secret/edit" } }
    event.breadcrumbs = Sentry::BreadcrumbBuffer.new(5)
    event.breadcrumbs.record(Sentry::Breadcrumb.new(category: "redirect_to.action_controller", message: "to /s/the-secret",
      data: { status: 302, location: "https://dobase.example.com/s/the-secret?folder_id=3" }))

    report = ErrorReporting.scrub(event).to_h.to_json

    assert_not_includes report, "the-secret"
    assert_includes report, "https://dobase.example.com/s/[FILTERED]?folder_id=3"
    assert_includes report, "/s/[FILTERED]/download"
  end

  test "an error outside a request is reported too" do
    event = Sentry::ErrorEvent.new(configuration: Sentry::Configuration.new)

    assert_same event, ErrorReporting.scrub(event)
  end

  test "an error the app catches and reports itself reaches the collector, without the mail it was about" do
    reports = reports_of do
      Rails.error.report(RuntimeError.new("caught"), context: { mail_account_id: 7, message_id: "abc@mail.example.com", sync_error: "ann@example.com refused" })
      Rails.error.handle { raise Net::SMTPFatalError.new(nil, message: "550 5.1.1 <bob@example.com>: no such user") }
      Rails.error.handle { Mail::AddressList.new("Private Person <<a@@b") }
      Rails.error.handle { JSON.parse("private {") }
      Rails.error.handle { ActiveRecord::Base.connection.execute("INSERT INTO nowhere VALUES ('it''s private')") }
    end

    assert_equal 5, reports.size
    said = reports.flat_map { |report| report.dig("exception", "values").map { |error| error["value"] } << report["contexts"].to_s }.join("\n")
    assert_includes said, "caught"
    assert_includes said, "abc@mail.example.com"
    assert_includes said, "550 5.1.1 <[address]>: no such user"
    assert_includes said, "INSERT INTO nowhere VALUES ('?')"
    assert_no_match(/private|ann@example|bob@example|a@@b/i, said)
  end

  test "an error with text that can't be gone through is still told, without its texts" do
    reports = reports_of do
      Rails.error.report(RuntimeError.new("private"), context: { folder: "private".encode("UTF-16LE") })
    end

    assert_equal [ "RuntimeError" ], reports.sole.dig("exception", "values").map { |error| error["type"] }
    assert_equal [ "[text left out]" ], reports.sole.dig("exception", "values").map { |error| error["value"] }
    assert_empty reports.sole["contexts"]
  end

  test "what an error was given is left out, also when its end is cut off" do
    said = reports_of do
      Rails.error.handle { {}.fetch("private subject") }
      Rails.error.handle { Integer("private text") }
      Rails.error.handle { Integer('Re: the "private plan" for private Ann') }
      Rails.error.handle { ActiveRecord::Base.connection.execute(%(SELECT "it's", 'private #{"x" * 9000}' FROM nowhere)) }
    end.flat_map { |report| report.dig("exception", "values").map { |error| error["value"] } }.join("\n")

    assert_includes said, 'key not found: "?"'
    assert_includes said, %(SELECT "it's", '?')
    assert_no_match(/private/, said)
  end

  test "an error about a form keeps the names of its fields, apostrophes and all" do
    said = reports_of do
      Rails.error.handle { raise ActiveRecord::StatementInvalid, "Email can't be blank, Name can't be blank, x'5ec2e7' and 'private'" }
    end.sole.dig("exception", "values").sole["value"]

    assert_equal "Email can't be blank, Name can't be blank, x'?' and '?' (ActiveRecord::StatementInvalid)", said
  end

  test "an error around another one doesn't say what was left out of that one" do
    said = reports_of do
      [ -> { ActiveRecord::Base.connection.execute("SELECT 'private' FROM nowhere") }, -> { JSON.parse("private {") }, -> { {}.fetch("private") } ].each do |failing|
        Rails.error.handle do
          failing.call
        rescue StandardError => error
          raise "Around it: #{error.message}"
        end
      end
    end.flat_map { |report| report.dig("exception", "values").map { |error| error["value"] } }

    assert_operator said.size, :>=, 6
    assert_no_match(/private/, said.join("\n"))
  end

  test "what was searched for on the page before, or in the tile that asked, is not sent" do
    event = Sentry::ErrorEvent.new(configuration: Sentry::Configuration.new)
    event.rack_env = Rack::MockRequest.env_for("https://dobase.example.com/", "HTTP_REFERER" => "https://dobase.example.com/tools/1/mails?q=private",
      "HTTP_X_TILE_ADDRESS" => "https://dobase.example.com/tools/1/mails?q=private&from=bob%40example.com")

    headers = ErrorReporting.scrub(event).request.headers
    assert_equal [ "https://dobase.example.com/tools/1/mails" ] * 2, headers.values_at("Referer", "X-Tile-Address")
  end

  private
    # What a collector would get while the block runs: set up as the app does it, with a
    # transport of the gem's own that sends nothing
    def reports_of
      with_env("SENTRY_DSN" => "https://public@errors.example.com/1") { ErrorReporting.configure! }
      setup_sentry_test
      yield
      sentry_events.map { |event| JSON.parse(event.to_h.to_json) }
    ensure
      teardown_sentry_test
      Sentry.close
      Rails.error.unsubscribe(Sentry::Rails::ErrorSubscriber)
    end

    def event_of_a_request
      Sentry::ErrorEvent.new(configuration: Sentry::Configuration.new).tap do |event|
        event.rack_env = Rack::MockRequest.env_for("https://dobase.example.com/s/the-secret")
      end
    end

    def with_env(values)
      previous = values.transform_values { |_| nil }.merge(ENV.slice(*values.keys))
      values.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
      yield
    ensure
      previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    end
end
