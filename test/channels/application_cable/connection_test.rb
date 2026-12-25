# frozen_string_literal: true

require "test_helper"

module ApplicationCable
  class ConnectionTest < ActionCable::Connection::TestCase
    include ActionCable::TestHelper

    setup do
      @user = users(:one)
    end

    test "a page connects by its session" do
      session = @user.sessions.create!(user_agent: "test", ip_address: "127.0.0.1")
      cookies.signed[:session_id] = session.id

      connect

      assert_equal @user, connection.current_user
      assert_nil connection.access_token
    end

    test "a listener connects by its access token, read-only ones too" do
      token = @user.access_tokens.create!(name: "Listener", permission: "read")

      connect headers: { "Authorization" => "Bearer #{token.token}" }

      assert_equal @user, connection.current_user
      assert_equal token, connection.access_token
      assert_not_nil token.reload.last_used_at
    end

    test "a token that doesn't exist is turned away, also beside a good session" do
      session = @user.sessions.create!(user_agent: "test", ip_address: "127.0.0.1")
      cookies.signed[:session_id] = session.id

      assert_reject_connection { connect headers: { "Authorization" => "Bearer dobase_nothing" } }
    end

    test "nobody is turned away" do
      assert_reject_connection { connect }
    end

    test "a token in the address is no token" do
      token = @user.access_tokens.create!(name: "Listener")

      assert_reject_connection { connect params: { token: token.token, access_token: token.token } }
    end

    test "a session nobody used for months is turned away, as it is on a page" do
      session = @user.sessions.create!(user_agent: "test", ip_address: "127.0.0.1")
      session.update_column(:last_active_at, (Session::INACTIVITY_LIMIT + 1.day).ago)
      cookies.signed[:session_id] = session.id

      assert_reject_connection { connect }
    end

    test "ending a session closes its pages' connections, which then can't come back" do
      session = @user.sessions.create!(user_agent: "test", ip_address: "127.0.0.1")
      cookies.signed[:session_id] = session.id
      connect
      pages = "action_cable/#{connection.connection_identifier}"

      assert_broadcast_on(pages, type: "disconnect", reconnect: true) { session.destroy! }
      assert_reject_connection { connect }
    end

    test "a connection that didn't hear its session end is closed by what it asks next" do
      session = @user.sessions.create!(user_agent: "test", ip_address: "127.0.0.1")
      cookies.signed[:session_id] = session.id
      connect
      closed = nil
      connection.define_singleton_method(:close) { |**how| closed = how }
      assert_not connection.close_without_session

      Session.where(id: session.id).delete_all
      asked = false
      connection.run_callbacks(:command) { asked = true }

      assert_not asked
      assert_equal({ reason: "unauthorized", reconnect: false }, closed)
    end

    test "every channel looks whether its session is still there" do
      Rails.application.eager_load!

      ActionCable::Channel::Base.descendants.select(&:name).each do |channel|
        asked = []
        listener = Object.new
        listener.define_singleton_method(:method_missing) { |name, *| asked << name }
        channel.periodic_timers.each { |callback, _| listener.instance_exec(&callback) }

        assert_includes asked, :close_without_session, channel.name
      end
    end

    test "ending a session leaves someone else's pages and the token listeners alone" do
      session = @user.sessions.create!(user_agent: "test", ip_address: "127.0.0.1")
      theirs = users(:two).sessions.create!(user_agent: "test", ip_address: "127.0.0.1")
      cookies.signed[:session_id] = theirs.id
      connect
      others = "action_cable/#{connection.connection_identifier}"
      token = @user.access_tokens.create!(name: "Listener")
      connect headers: { "Authorization" => "Bearer #{token.token}" }
      listener = "action_cable/#{connection.connection_identifier}"

      assert_no_broadcasts(others) { assert_no_broadcasts(listener) { session.destroy! } }
    end

    test "revoking a token closes its connections, and nobody else's" do
      token = @user.access_tokens.create!(name: "Listener")
      other = @user.access_tokens.create!(name: "Another")
      connect headers: { "Authorization" => "Bearer #{token.token}" }
      mine = "action_cable/#{connection.connection_identifier}"
      connect headers: { "Authorization" => "Bearer #{other.token}" }
      others = "action_cable/#{connection.connection_identifier}"
      assert_not_equal mine, others

      assert_no_broadcasts(others) do
        assert_broadcast_on(mine, type: "disconnect", reconnect: false) { token.destroy! }
      end
    end
  end
end
