# frozen_string_literal: true

require "test_helper"

class ErrorReportingTest < ActiveSupport::TestCase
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

  private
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
