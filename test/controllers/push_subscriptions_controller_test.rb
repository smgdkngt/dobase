# frozen_string_literal: true

require "test_helper"

class PushSubscriptionsControllerTest < ActionDispatch::IntegrationTest
  include WebPushTestHelper

  setup do
    @user = users(:one)
    sign_in_as @user
  end

  test "returns 404 when VAPID is not configured" do
    post push_subscription_path, params: sample_push_subscription_params, as: :json
    assert_response :not_found

    delete push_subscription_path, params: { endpoint: "https://fcm.googleapis.com/fcm/send/1" }, as: :json
    assert_response :not_found
  end

  test "creates a session-bound subscription and destroys it" do
    params = sample_push_subscription_params
    with_vapid_keys do
      assert_difference -> { @user.push_subscriptions.count }, 1 do
        post push_subscription_path, params: params, headers: { "User-Agent" => "Mozilla/5.0 Chrome/135.0" }, as: :json
      end
      assert_response :created
      created = @user.push_subscriptions.last
      assert_equal created.id, response.parsed_body["id"]
      assert_equal Current.session.id, created.session_id

      assert_difference -> { @user.push_subscriptions.count }, -1 do
        delete push_subscription_path, params: { endpoint: params[:endpoint] }, as: :json
      end
      assert_response :no_content
    end
  end

  test "signing out removes the current session's subscriptions and legacy sessionless ones while keeping other sessions" do
    other_session = @user.sessions.create!
    other_sub = PushSubscription.subscribe!(user: @user, session: other_session, **sample_push_subscription_params)
    legacy_sub = PushSubscription.subscribe!(user: @user, **sample_push_subscription_params)

    with_vapid_keys do
      post push_subscription_path, params: sample_push_subscription_params, as: :json
      assert_response :created
      current_sub_id = response.parsed_body["id"]

      delete logout_path
      assert_redirected_to new_session_path

      assert_not PushSubscription.exists?(current_sub_id)
      assert_not PushSubscription.exists?(legacy_sub.id)
      assert PushSubscription.exists?(other_sub.id)
    end
  end

  test "revoking a session removes its push subscriptions" do
    other_session = @user.sessions.create!
    other_sub = PushSubscription.subscribe!(user: @user, session: other_session, **sample_push_subscription_params)

    with_vapid_keys do
      post push_subscription_path, params: sample_push_subscription_params, as: :json
      assert_response :created
      current_sub_id = response.parsed_body["id"]

      delete user_session_path(other_session)
      assert_redirected_to edit_profile_path(tab: "sessions")

      assert_not PushSubscription.exists?(other_sub.id)
      assert PushSubscription.exists?(current_sub_id)

      third_session = @user.sessions.create!
      third_sub = PushSubscription.subscribe!(user: @user, session: third_session, **sample_push_subscription_params)

      delete profile_other_sessions_path
      assert_redirected_to edit_profile_path(tab: "sessions")

      assert_not PushSubscription.exists?(third_sub.id)
      assert PushSubscription.exists?(current_sub_id)
    end
  end

  test "rejects invalid endpoints, disallowed hosts, off-curve keys, and bad payloads with 422" do
    with_vapid_keys do
      post push_subscription_path, params: { endpoint: "http://localhost/bad", p256dh: "x", auth: "y" }, as: :json
      assert_response :unprocessable_entity
      assert response.parsed_body["errors"].present?

      post push_subscription_path, params: sample_push_subscription_params(endpoint: "https://evil.example.com/push/1"), as: :json
      assert_response :unprocessable_entity

      post push_subscription_path, params: sample_push_subscription_params(endpoint: "https://fcm.googleapis.com:8443/fcm/send/1"), as: :json
      assert_response :unprocessable_entity

      bad_p256dh = Base64.urlsafe_encode64("\x04".b + "\x00".b * 64, padding: false)
      post push_subscription_path, params: sample_push_subscription_params.merge(p256dh: bad_p256dh), as: :json
      assert_response :unprocessable_entity
    end
  end

  test "taking over another user's endpoint is refused from a different browser session and allowed from the same browser session" do
    other_sub = PushSubscription.subscribe!(user: users(:two), session: users(:two).sessions.create!, **sample_push_subscription_params)

    with_vapid_keys do
      # Different browser session: refused with 422
      post push_subscription_path, params: sample_push_subscription_params(endpoint: other_sub.endpoint), as: :json
      assert_response :unprocessable_entity
      assert_equal users(:two), other_sub.reload.user

      # Same browser session: user one subscribes, then user two signs in on the same browser session and replaces it
      shared_params = sample_push_subscription_params
      post push_subscription_path, params: shared_params, as: :json
      assert_response :created
      shared_id = response.parsed_body["id"]

      sign_in_as users(:two)
      replacement = sample_push_subscription_params(endpoint: shared_params[:endpoint])
      post push_subscription_path, params: replacement, as: :json
      assert_response :created
      assert_equal shared_id, response.parsed_body["id"]
      assert_equal users(:two), PushSubscription.find(shared_id).user
      assert_equal Current.session.id, PushSubscription.find(shared_id).session_id
    end
  end

  test "cannot delete another user's subscription" do
    other_sub = PushSubscription.subscribe!(user: users(:two), **sample_push_subscription_params)

    with_vapid_keys do
      assert_no_difference -> { PushSubscription.count } do
        delete push_subscription_path, params: { endpoint: other_sub.endpoint }, as: :json
      end
      assert_response :no_content

      assert_no_difference -> { PushSubscription.count } do
        delete profile_push_subscription_path(other_sub)
      end
      assert_redirected_to root_path
    end
  end

  test "removes own subscription from profile notifications" do
    sub = PushSubscription.subscribe!(user: @user, **sample_push_subscription_params)

    with_vapid_keys do
      assert_difference -> { @user.push_subscriptions.count }, -1 do
        delete profile_push_subscription_path(sub)
      end
      assert_redirected_to edit_profile_path(tab: "notifications")
    end
  end

  test "refuses access tokens and unauthenticated requests" do
    with_vapid_keys do
      sign_out

      post push_subscription_path, params: sample_push_subscription_params, as: :json
      assert_response :unauthorized

      post push_subscription_path, params: sample_push_subscription_params, headers: api_headers(@user), as: :json
      assert_response :forbidden
    end
  end

  test "push UI and vapid meta tag are hidden when VAPID is not configured" do
    get edit_profile_path
    assert_response :success
    assert_select "meta[name='vapid-public-key']", count: 0
    assert_select "[data-controller='push-subscription']", count: 0

    get notifications_path, headers: { "Turbo-Frame" => "notifications" }
    assert_select "[data-notifications-target='pushOffer']", count: 0
    assert_select "[data-notifications-target='desktopOffer']", count: 1

    get notifications_path, headers: {
      "Turbo-Frame" => "notifications",
      "User-Agent" => "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15"
    }
    assert_select "[data-notifications-target='desktopOffer']", count: 0
  end

  test "push UI, vapid meta tag, and subscribed devices appear when VAPID is configured without exposing raw endpoints" do
    sub = PushSubscription.subscribe!(
      user: @user,
      **sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/secret-token-xyz"),
      user_agent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1"
    )

    with_vapid_keys do |keys|
      get edit_profile_path
      assert_response :success
      assert_select "meta[name='vapid-public-key'][content='#{keys[:public_key]}']", count: 1
      assert_select "[data-controller='push-subscription']", count: 1
      assert_select "a[href='#{profile_push_subscription_path(sub)}']"
      assert_not_includes response.body, "secret-token-xyz"

      get notifications_path, headers: { "Turbo-Frame" => "notifications" }
      assert_select "[data-notifications-target='pushOffer']", count: 1
      assert_select "[data-notifications-target='iosPushHint']", count: 1
      assert_select "[data-notifications-target='desktopOffer']", count: 0
    end
  end

  test "service worker template includes push handlers only when VAPID is configured" do
    disabled_js = Rails::PwaController.render(template: "pwa/service-worker", formats: [ :js ], layout: false)
    assert_not_includes disabled_js, 'addEventListener("push"'
    assert_not_includes disabled_js, 'addEventListener("notificationclick"'

    with_vapid_keys do
      enabled_js = Rails::PwaController.render(template: "pwa/service-worker", formats: [ :js ], layout: false)
      assert_includes enabled_js, 'addEventListener("push"'
      assert_includes enabled_js, 'addEventListener("notificationclick"'
    end
  end
end
