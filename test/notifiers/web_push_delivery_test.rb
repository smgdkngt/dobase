# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

class WebPushDeliveryTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  include WebPushTestHelper

  setup do
    @actor = users(:one)
    @recipient = users(:two)
    @tool = tools(:shared_board)
    @card = cards(:first_task)
    @todo = todo_items(:pending_one)
    @todo_comment = todo_comments(:first_comment)
  end

  teardown do
    NotificationPresence.reset!
    PushNotifications.reset_rate_limits!
  end

  test "enqueues no web push jobs when VAPID keys are not configured" do
    PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params)

    perform_enqueued_jobs only: Noticed::EventJob do
      MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "a card").deliver(@recipient)
    end

    assert_enqueued_jobs 0, only: Noticed::DeliveryMethods::WebPush
  end

  test "delivers web push for mentions, assignments, and comments with VAPID and aes128gcm headers" do
    sub = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params)
    card_comment = Boards::Comment.create!(card: @card, user: @actor, body: "Looks good")

    with_vapid_keys do |keys|
      req = stub_request(:post, sub.endpoint)
        .with(headers: {
          "Authorization" => /\Avapid t=[^,]+,k=#{Regexp.escape(keys[:public_key])}\z/,
          "Content-Encoding" => "aes128gcm",
          "TTL" => "86400"
        })
        .to_return(status: 201)

      perform_enqueued_jobs do
        MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "a card").deliver(@recipient)
        CardAssignmentNotifier.with(card: @card, assigner: @actor, tool: @tool).deliver(@recipient)
        TodoAssignmentNotifier.with(item: @todo, assigner: @actor, tool: @tool).deliver(@recipient)
        CardCommentNotifier.with(comment: card_comment, commenter: @actor, card: @card, tool: @tool).deliver(@recipient)
        TodoCommentNotifier.with(comment: @todo_comment, commenter: @actor, item: @todo, tool: @tool).deliver(@recipient)
      end

      assert_requested req, times: 5
    end
  end

  test "skips web push when recipient has a live page open" do
    sub = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params)
    NotificationPresence.connect(@recipient.id)

    with_vapid_keys do
      req = stub_request(:post, sub.endpoint).to_return(status: 201)

      perform_enqueued_jobs only: Noticed::EventJob do
        CardAssignmentNotifier.with(card: @card, assigner: @actor, tool: @tool).deliver(@recipient)
      end

      assert_enqueued_jobs 0, only: Noticed::DeliveryMethods::WebPush
      assert_not_requested req
    end
  end

  test "respects user notification level settings" do
    sub = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params)
    @recipient.update!(notification_level: "mentions")
    card_comment = Boards::Comment.create!(card: @card, user: @actor, body: "Note")

    with_vapid_keys do
      req = stub_request(:post, sub.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        CardCommentNotifier.with(comment: card_comment, commenter: @actor, card: @card, tool: @tool).deliver(@recipient)
      end
      assert_not_requested req

      perform_enqueued_jobs do
        CardAssignmentNotifier.with(card: @card, assigner: @actor, tool: @tool).deliver(@recipient)
      end
      assert_requested req, times: 1
    end
  end

  test "removes expired subscriptions on 404 or 410 while still delivering to other devices" do
    gone = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/gone"))
    missing = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/missing"))
    active = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/active"))

    with_vapid_keys do
      stub_request(:post, gone.endpoint).to_return(status: 410)
      stub_request(:post, missing.endpoint).to_return(status: 404)
      active_req = stub_request(:post, active.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "a card").deliver(@recipient)
      end

      assert_not PushSubscription.exists?(gone.id)
      assert_not PushSubscription.exists?(missing.id)
      assert PushSubscription.exists?(active.id)
      assert_requested active_req, times: 1
    end
  end

  test "rescues Unauthorized, PayloadTooLarge, and ResponseError per subscription without deleting or retrying" do
    unauth = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/unauth"))
    too_large = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/large"))
    server_err = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/err"))
    healthy = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/healthy"))

    with_vapid_keys do
      unauth_req = stub_request(:post, unauth.endpoint).to_return(status: 401)
      large_req = stub_request(:post, too_large.endpoint).to_return(status: 413)
      err_req = stub_request(:post, server_err.endpoint).to_return(status: 500)
      healthy_req = stub_request(:post, healthy.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "a card").deliver(@recipient)
      end

      assert PushSubscription.exists?(unauth.id)
      assert PushSubscription.exists?(too_large.id)
      assert PushSubscription.exists?(server_err.id)
      assert_requested unauth_req, times: 1
      assert_requested large_req, times: 1
      assert_requested err_req, times: 1
      assert_requested healthy_req, times: 1
    end
  end

  test "rescues unexpected errors per subscription so other devices still receive one push without retrying the job" do
    broken = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/broken"))
    healthy = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/healthy"))
    # Simulate a legacy corrupt key stored directly in the DB
    broken.update_column(:p256dh, Base64.urlsafe_encode64("\x04".b + "\x00".b * 64, padding: false))

    with_vapid_keys do
      healthy_req = stub_request(:post, healthy.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "a card").deliver(@recipient)
      end

      assert PushSubscription.exists?(broken.id)
      assert_requested healthy_req, times: 1
    end
  end

  test "refuses an endpoint resolving to a private IP right before sending without making an HTTP request" do
    rebound = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://updates.push.services.mozilla.com/wpush/v2/rebound"))
    healthy = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/healthy"))
    previous_resolver = RemoteHost.resolver
    RemoteHost.resolver = ->(host) { host.include?("mozilla") ? [ "127.0.0.1" ] : [ "203.0.113.10" ] }

    with_vapid_keys do
      rebound_req = stub_request(:post, rebound.endpoint).to_return(status: 201)
      healthy_req = stub_request(:post, healthy.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "a card").deliver(@recipient)
      end

      assert_not_requested rebound_req
      assert_requested healthy_req, times: 1
    end
  ensure
    RemoteHost.resolver = previous_resolver if previous_resolver
  end

  test "caps payload body at 1,000 characters" do
    sub = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params)
    sent_payloads = []
    original_send = PushNotifications.method(:payload_send)

    PushNotifications.define_singleton_method(:payload_send) do |**kwargs|
      sent_payloads << JSON.parse(kwargs[:message])
      original_send.call(**kwargs)
    end

    with_vapid_keys do
      req = stub_request(:post, sub.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        MentionNotifier.with(
          mentioner: @actor,
          tool: @tool,
          url: "/tools/#{@tool.id}/board",
          context: "x" * 2000
        ).deliver(@recipient)
      end

      assert_requested req, times: 1
    end

    assert_equal 1, sent_payloads.size
    body = sent_payloads.first.dig("options", "body")
    assert_equal 1000, body.length
    assert body.end_with?("...")
  ensure
    PushNotifications.define_singleton_method(:payload_send, original_send) if original_send
  end

  test "skips subscription on 429 without deleting or retrying and honours Retry-After" do
    throttled = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/throttled"))
    throttled_no_header = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/throttled-plain"))
    healthy = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/healthy"))

    with_vapid_keys do
      throttled_req = stub_request(:post, throttled.endpoint).to_return(status: 429, headers: { "Retry-After" => "120" })
      plain_429_req = stub_request(:post, throttled_no_header.endpoint).to_return(status: 429)
      healthy_req = stub_request(:post, healthy.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "first").deliver(@recipient)
      end

      assert PushSubscription.exists?(throttled.id)
      assert PushSubscription.exists?(throttled_no_header.id)
      assert_requested throttled_req, times: 1
      assert_requested plain_429_req, times: 1
      assert_requested healthy_req, times: 1

      # Second delivery within Retry-After skips the throttled subscription without another HTTP request
      perform_enqueued_jobs do
        MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "second").deliver(@recipient)
      end

      assert_requested throttled_req, times: 1
      assert_requested plain_429_req, times: 2
      assert_requested healthy_req, times: 2

      # After Retry-After elapses, delivery resumes
      travel 121.seconds do
        stub_request(:post, throttled.endpoint).to_return(status: 201)
        perform_enqueued_jobs do
          MentionNotifier.with(mentioner: @actor, tool: @tool, url: "/tools/#{@tool.id}/board", context: "third").deliver(@recipient)
        end
        assert_requested throttled_req, times: 2
      end
    end
  end

  test "does not push notifications already marked read before delivery" do
    sub = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params)

    with_vapid_keys do
      req = stub_request(:post, sub.endpoint).to_return(status: 201)

      perform_enqueued_jobs only: Noticed::EventJob do
        CardAssignmentNotifier.with(card: @card, assigner: @actor, tool: @tool).deliver(@recipient)
      end

      @recipient.notifications.update_all(read_at: Time.current)
      perform_enqueued_jobs only: Noticed::DeliveryMethods::WebPush

      assert_not_requested req
    end
  end

  test "does not push for non-push notifiers" do
    sub = PushSubscription.subscribe!(user: @recipient, **sample_push_subscription_params)

    with_vapid_keys do
      req = stub_request(:post, sub.endpoint).to_return(status: 201)

      perform_enqueued_jobs do
        CardMovedNotifier.with(card: @card, mover: @actor, tool: @tool, column: columns(:in_progress)).deliver(@recipient)
      end

      assert_not_requested req
    end
  end
end
