# frozen_string_literal: true

require "test_helper"

# Some addresses carry their secret in the path: whoever reads the log or an error
# report could open them. Each is asked for here as a browser would, and the secret
# may show up in neither.
class SecretLinksTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  # What a route's parameter may be called when it is no secret. A name that is neither
  # here nor in filter_parameters fails the test below: decide which of the two it is.
  HARMLESS = /\A(id|\w+_id|format|path|filename|name|emoji)\z/

  test "a link to reset a password" do
    token = users(:one).password_reset_token

    log = logged { get edit_password_path(token) }
    assert_response :success
    assert_kept_out token, log
    assert_match %r{Started GET "/passwords/\[FILTERED\]/edit" for \S+ at \d{4}}, log
    assert_match(/Completed 200 OK in \d+ms/, log)

    log = logged { patch password_path(token), params: { password: "one", password_confirmation: "another" } }
    assert_response :redirect
    assert_kept_out token, log
    assert_match %r{Redirected to http://www\.example\.com/passwords/\[FILTERED\]/edit}, log
  end

  test "an invitation" do
    invitation = Invitation.create!(tool: tools(:my_files), invited_by: users(:one), email: users(:two).email_address)
    sign_in_as users(:one)

    log = logged { post invitation_acceptance_path(token: invitation.token) }
    assert_redirected_to invitation_acceptance_path(token: invitation.token)
    assert_kept_out invitation.token, log
    assert_match %r{Started POST "/invitations/\[FILTERED\]/accept"}, log
    assert_match %r{Redirected to http://www\.example\.com/invitations/\[FILTERED\]/accept}, log
  end

  test "a shared file, its download and an address under it that doesn't exist" do
    token = file_shares(:readme_share).token

    log = logged { get share_path(token, folder_id: 3) }
    assert_kept_out token, log
    assert_match %r{Started GET "/s/\[FILTERED\]\?folder_id=3"}, log

    log = logged { get share_download_path(token) }
    assert_kept_out token, log
    assert_match %r{Started GET "/s/\[FILTERED\]/download"}, log

    log = logged { get "/s/#{token}/no/such/page" }
    assert_response :not_found
    assert_kept_out token, log
    assert_match %r{No route matches \[GET\] "/s/\[FILTERED\]/no/such/page"}, log
  end

  test "a link to join a demo" do
    token = users(:one).signed_id(purpose: :demo_join)

    log = logged { get demo_join_path(token) }
    assert_kept_out token, log
    assert_match %r{Started GET "/demo/joins/\[FILTERED\]"}, log
  end

  test "one that is opened in the installed app, or by it" do
    token = file_shares(:readme_share).token

    log = logged { get "/app/s/#{token}" }
    assert_response :success
    assert_kept_out token, log
    assert_match(/"path" => "s\/\[FILTERED\]"/, log)

    sign_in_as users(:one)
    log = logged { get "/open?url=#{CGI.escape("web+dobase://s/#{token}")}" }
    assert_response :redirect
    assert_kept_out token, log
  end

  test "an upload's own address, and the one on disk it leads to" do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("numbers"), filename: "report.txt", content_type: "text/plain")

    log = logged { get rails_blob_path(blob) }
    assert_response :redirect
    on_disk = URI.parse(response.location).path
    assert_kept_out path.split("/")[-2], log
    assert_kept_out on_disk.split("/")[-2], log
    assert_match %r{Started GET "/rails/active_storage/blobs/redirect/\[FILTERED\]/report\.txt"}, log

    log = logged { get on_disk }
    assert_response :success
    assert_kept_out on_disk.split("/")[-2], log
    assert_match %r{Started GET "/rails/active_storage/disk/\[FILTERED\]/report\.txt"}, log
  end

  test "codes in the query and in a form" do
    sign_in_as users(:one)

    log = logged { get new_oauth_device_path(user_code: "BCDF-GHJK") }
    assert_kept_out "BCDF-GHJK", log
    log = logged { post oauth_tokens_path, params: { grant_type: "authorization_code", code: "one-time-code", code_verifier: "its-verifier" } }
    assert_kept_out "one-time-code", log
    assert_kept_out "its-verifier", log
  end

  test "a mail with such a link in it" do
    log = logged { perform_enqueued_jobs { post passwords_path, params: { email_address: users(:one).email_address } } }

    assert_match "Delivered mail", log
    assert_no_match %r{/passwords/(?!\[FILTERED\])\S+/edit}, log
  end

  test "an error report" do
    # Not written out here: a report brings the lines of code around the error along
    token, shared, in_query = users(:one).password_reset_token, SecureRandom.hex, SecureRandom.hex
    report = reported do
      get edit_password_path(token), headers: { "Referer" => "#{share_url(shared)}?token=#{in_query}" }
    end

    [ token, shared, in_query ].each { |secret| assert_kept_out secret, report.to_json }
    assert_equal "http://www.example.com/passwords/[FILTERED]/edit", report[:request][:url]
    assert_equal "http://www.example.com/s/[FILTERED]?token=[FILTERED]", report[:request][:headers]["Referer"]
    assert_match "Can't show /passwords/[FILTERED]/edit", report[:exception][:values].sole[:value]
  end

  test "no route has a secret in its path that would be logged" do
    parameters = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    secrets = 0

    Rails.application.routes.routes.each do |route|
      route.path.spec.to_s.scan(/[:*](\w+)/).flatten.each do |name|
        next if parameters.filter_param(name, "value") == "value" && name.match?(HARMLESS)

        address = route.path.spec.to_s.delete("()").gsub(/[:*](\w+)/) { $1 == name ? "the-secret" : "other" }
        assert_kept_out "the-secret", formatted(%(Started GET "#{address}" for 127.0.0.1))
        secrets += 1
      end
    end

    assert_operator secrets, :>, 10
  end

  test "what is no secret stays as it is" do
    [ 'Started GET "/passwords/new" for 127.0.0.1', 'Started GET "/tools/12/files/items/7?view=list" for 127.0.0.1',
      'Started DELETE "/people/invitations/3" for 127.0.0.1', '  Parameters: {"assigned_user_id" => "7"}',
      "Rendered tools/files/shares/show.html.erb" ].each do |line|
      assert_equal line, SecretLinks.filter(line)
    end
  end

  test "every way such an address is written" do
    { "//s//the-secret/download" => "//s//[FILTERED]/download",
      "/s/the-secret.json" => "/s/[FILTERED]",
      "/app/s/the-secret" => "/app/s/[FILTERED]",
      "url=https%3A%2F%2Fdobase.example.com%2Fs%2Fthe-secret&a=1" => "url=https%3A%2F%2Fdobase.example.com%2Fs%2F[FILTERED]&a=1",
      "web+dobase://s/the-secret" => "web+dobase://s/[FILTERED]",
      "web+dobase:s/the-secret" => "web+dobase:s/[FILTERED]",
      %("url" => "web dobase://s/the-secret") => %("url" => "web dobase://s/[FILTERED]"),
      "/open?url=web+dobase%3A%2F%2Fs%2Fthe-secret" => "/open?url=web+dobase%3A%2F%2Fs%2F[FILTERED]",
      "/open?url=web%20dobase%3A%2F%2Fs%2Fthe-secret" => "/open?url=web%20dobase%3A%2F%2Fs%2F[FILTERED]",
      "/open?url=web%2Bdobase://s/the-secret&a=1" => "/open?url=web%2Bdobase://s/[FILTERED]&a=1",
      "/open?url=WEB%2BDOBASE%3A%2F%2Fs%2Fthe-secret" => "/open?url=WEB%2BDOBASE%3A%2F%2Fs%2F[FILTERED]",
      %("path" => "app/s/the-secret") => %("path" => "app/s/[FILTERED]"),
      "[/s/the-secret]" => "[/s/[FILTERED]",
      "http://localhost:3000/s/the-secret?a=1&token=x&b=2" => "http://localhost:3000/s/[FILTERED]?a=1&token=[FILTERED]&b=2",
      "https://client.example.com/callback?code=abc&state=s" => "https://client.example.com/callback?code=[FILTERED]&state=s",
      "/rails/active_storage/representations/redirect/one/two/a.png" =>
        "/rails/active_storage/representations/redirect/[FILTERED]/[FILTERED]/a.png",
      "/s/the-secret\xFF/download" => "/s/[FILTERED]/download" }.each do |address, filtered|
      assert_equal filtered, SecretLinks.filter(address)
    end
  end

  test "production's logger, with a request's number before each line" do
    output = StringIO.new
    logger = ActiveSupport::TaggedLogging.logger(output)
    SecretLinks.keep_out_of(logger)

    logger.tagged("request-1") { logger.info(%(Started GET "/s/the-secret" for 127.0.0.1)) }
    logger.tagged("request-2").info(%(Started GET "/s/the-secret" for 127.0.0.1))

    assert_equal <<~LOG, output.string
      [request-1] Started GET "/s/[FILTERED]" for 127.0.0.1
      [request-2] Started GET "/s/[FILTERED]" for 127.0.0.1
    LOG
  end

  test "a page with a secret in its address tells other sites nothing but the host" do
    [ share_path(file_shares(:readme_share).token), edit_password_path(users(:one).password_reset_token) ].each do |page|
      get page
      assert_equal "strict-origin-when-cross-origin", response.headers["Referrer-Policy"]
    end
  end

  private
    # What production's log says of the block: its level, and the app's own way of writing a line
    def logged
      output = StringIO.new
      logger = ActiveSupport::Logger.new(output, level: :info, formatter: Rails.logger.formatter)
      Rails.logger.broadcast_to(logger)
      yield
      output.string
    ensure
      Rails.logger.stop_broadcasting_to(logger)
    end

    def formatted(line)
      Rails.logger.formatter.call("INFO", Time.current, nil, line)
    end

    # The report of a request that fails with its own address in the message, as the collector gets it
    def reported(&request)
      Sentry.init do |config|
        config.dsn = "https://public@errors.example.com/1"
        config.transport.transport_class = Sentry::DummyTransport
        config.background_worker_threads = 0
        config.before_send = ->(event, _hint) { ErrorReporting.scrub(event) }
      end
      failing = ->(*) { raise "Can't show #{Sentry.get_current_scope.rack_env["PATH_INFO"]}" }
      PasswordsController.before_action(failing, prepend: true)

      assert_raises(RuntimeError, &request)
      Sentry.get_current_client.transport.events.sole.to_h
    ensure
      PasswordsController.skip_before_action(failing)
      Sentry.close
    end

    def assert_kept_out(secret, text)
      assert_empty text.scan(/.{0,80}#{Regexp.escape(secret)}/)
    end
end
