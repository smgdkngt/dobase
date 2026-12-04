# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

class PushNotificationsTest < ActiveSupport::TestCase
  include WebPushTestHelper

  test "configured? requires all three VAPID values with mailto: or https: subject and is false in demo mode" do
    assert_not PushNotifications.configured?

    with_vapid_keys do
      assert PushNotifications.configured?

      in_demo_mode do
        assert_not PushNotifications.configured?
      end
    end

    with_vapid_keys(subject: "https://dobase.example.com") do
      assert PushNotifications.configured?
    end

    [ nil, "", "admin@example.com", "http://dobase.example.com", "mailto:", "https://" ].each do |bad_subject|
      with_vapid_keys(subject: bad_subject) do
        assert_not PushNotifications.configured?, "expected configured? to be false for subject=#{bad_subject.inspect}"
      end
    end
  end

  test "warn_if_misconfigured logs a warning at boot when VAPID_SUBJECT is invalid or missing" do
    messages = []
    fake_logger = Struct.new(:messages) { def warn(msg) = messages << msg }.new(messages)

    PushNotifications.warn_if_misconfigured(logger: fake_logger)
    assert_empty messages

    with_vapid_keys(subject: "mailto:admin@example.com") do
      PushNotifications.warn_if_misconfigured(logger: fake_logger)
      assert_empty messages
    end

    with_vapid_keys(subject: "admin@example.com") do
      PushNotifications.warn_if_misconfigured(logger: fake_logger)
      assert_equal 1, messages.size
      assert_match(/VAPID_SUBJECT/, messages.last)
    end

    with_vapid_keys(subject: nil) do
      PushNotifications.warn_if_misconfigured(logger: fake_logger)
      assert_equal 2, messages.size
      assert_match(/VAPID_SUBJECT/, messages.last)
    end
  end

  test "payload_send posts encrypted payload through web-push gem with required headers" do
    sub = sample_push_subscription_params
    plaintext = JSON.generate(title: "Dobase", options: { body: "Hello secret body" })

    with_vapid_keys do |keys|
      req = stub_request(:post, sub[:endpoint])
        .with(headers: {
          "Content-Type" => "application/octet-stream",
          "Content-Encoding" => "aes128gcm",
          "TTL" => "86400",
          "Urgency" => "normal",
          "Authorization" => /\Avapid t=[^,]+,k=#{Regexp.escape(keys[:public_key])}\z/
        }) { |request| request.body.present? && !request.body.include?("Hello secret body") }
        .to_return(status: 201, body: "")

      response = PushNotifications.payload_send(
        endpoint: sub[:endpoint],
        p256dh: sub[:p256dh],
        auth: sub[:auth],
        message: plaintext
      )

      assert_equal "201", response.code
      assert_requested req, times: 1

      custom_req = stub_request(:post, sub[:endpoint])
        .with(headers: {
          "Content-Encoding" => "aes128gcm",
          "TTL" => "60",
          "Urgency" => "high",
          "Authorization" => /\Avapid t=[^,]+,k=#{Regexp.escape(keys[:public_key])}\z/
        })
        .to_return(status: 201, body: "")

      PushNotifications.payload_send(
        endpoint: sub[:endpoint],
        p256dh: sub[:p256dh],
        auth: sub[:auth],
        message: plaintext,
        ttl: 60,
        urgency: "high"
      )

      assert_requested custom_req, times: 1
    end
  end

  test "payload_send checks resolved addresses immediately before calling web-push gem" do
    sub = sample_push_subscription_params
    previous_resolver = RemoteHost.resolver
    RemoteHost.resolver = ->(_host) { [ "10.0.0.5" ] }

    with_vapid_keys do
      req = stub_request(:post, sub[:endpoint]).to_return(status: 201)

      assert_raises(PushNotifications::Error) do
        PushNotifications.payload_send(
          endpoint: sub[:endpoint],
          p256dh: sub[:p256dh],
          auth: sub[:auth],
          message: "{}"
        )
      end

      assert_not_requested req
    end
  ensure
    RemoteHost.resolver = previous_resolver if previous_resolver
  end

  test "payload_send raises web-push gem exceptions for error HTTP statuses" do
    sub = sample_push_subscription_params
    cases = {
      410 => WebPush::ExpiredSubscription,
      404 => WebPush::InvalidSubscription,
      401 => WebPush::Unauthorized,
      403 => WebPush::Unauthorized,
      413 => WebPush::PayloadTooLarge,
      429 => WebPush::TooManyRequests,
      500 => WebPush::ResponseError,
      400 => WebPush::ResponseError
    }

    with_vapid_keys do
      cases.each do |status, exception_class|
        stub_request(:post, sub[:endpoint]).to_return(status: status, headers: { "Retry-After" => "120" })

        error = assert_raises(exception_class, "expected #{exception_class} for HTTP #{status}") do
          PushNotifications.payload_send(endpoint: sub[:endpoint], p256dh: sub[:p256dh], auth: sub[:auth], message: "{}")
        end
        assert_equal status.to_s, error.response.code
      end
    end
  end

  test "parse_retry_after handles seconds, HTTP-date, blank, and invalid values" do
    assert_equal 120, PushNotifications.parse_retry_after("120")
    assert_nil PushNotifications.parse_retry_after(nil)
    assert_nil PushNotifications.parse_retry_after("")
    assert_nil PushNotifications.parse_retry_after("not-a-date")

    future_httpdate = (Time.current + 90).httpdate
    assert_includes 85..95, PushNotifications.parse_retry_after(future_httpdate)
  end

  test "verify_endpoint! allows only push service hosts over https:443 and refuses private/local IPs even with ALLOW_PRIVATE_NETWORK_HOSTS" do
    [
      "https://fcm.googleapis.com/fcm/send/1",
      "https://updates.push.services.mozilla.com/wpush/v2/1",
      "https://web.push.apple.com/Q1",
      "https://sandbox.push.apple.com/Q1",
      "https://wns2-bl2p.notify.windows.com/w/1"
    ].each do |good_endpoint|
      uri = PushNotifications.verify_endpoint!(good_endpoint)
      assert_equal URI.parse(good_endpoint), uri
    end

    [
      "http://fcm.googleapis.com/fcm/send/1",
      "https://fcm.googleapis.com:8443/fcm/send/1",
      "https://user@fcm.googleapis.com/fcm/send/1",
      "https://evil.fcm.googleapis.com/fcm/send/1",
      "https://push.services.mozilla.com/wpush/v2/1",
      "https://push.apple.com/Q1",
      "https://notify.windows.com/w/1",
      "https://push.example.net/sub/1",
      "https://localhost/sub/1",
      "https://127.0.0.1/sub/1"
    ].each do |bad_endpoint|
      assert_raises(PushNotifications::Error, "expected #{bad_endpoint} to be refused") do
        PushNotifications.verify_endpoint!(bad_endpoint)
      end
    end

    previous_resolver = RemoteHost.resolver
    previous_env = ENV["ALLOW_PRIVATE_NETWORK_HOSTS"]
    ENV["ALLOW_PRIVATE_NETWORK_HOSTS"] = "true"

    [ "127.0.0.1", "10.0.0.1", "192.168.1.5", "169.254.169.254", "::1", "fc00::1" ].each do |ip|
      RemoteHost.resolver = ->(_host) { [ ip ] }
      assert_raises(PushNotifications::Error, "expected #{ip} to be refused even with ALLOW_PRIVATE_NETWORK_HOSTS=true") do
        PushNotifications.verify_endpoint!("https://fcm.googleapis.com/fcm/send/1")
      end
    end
  ensure
    RemoteHost.resolver = previous_resolver if previous_resolver
    ENV["ALLOW_PRIVATE_NETWORK_HOSTS"] = previous_env
  end
end
