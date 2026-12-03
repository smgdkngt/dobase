# frozen_string_literal: true

require "test_helper"

module Profiles
  class OtherSessionsControllerTest < ActionDispatch::IntegrationTest
    setup do
      @user = users(:one)
      sign_in_as @user
      @current_session = Current.session
    end

    test "destroy signs out all other sessions and keeps the current one" do
      other_one = @user.sessions.create!(user_agent: "Firefox", ip_address: "198.51.100.1")
      other_two = @user.sessions.create!(user_agent: "Safari", ip_address: "198.51.100.2")
      someone_elses = users(:two).sessions.create!(user_agent: "Chrome", ip_address: "198.51.100.3")

      delete profile_other_sessions_path

      assert_redirected_to edit_profile_path(tab: "sessions")
      assert_equal "All other sessions have been signed out.", flash[:notice]
      assert Session.exists?(@current_session.id)
      assert_not Session.exists?(other_one.id)
      assert_not Session.exists?(other_two.id)
      assert Session.exists?(someone_elses.id)
    end

    test "destroy is forbidden for access tokens" do
      other = @user.sessions.create!(user_agent: "Firefox", ip_address: "198.51.100.1")

      delete profile_other_sessions_path, headers: api_headers(@user)

      assert_response :forbidden
      assert Session.exists?(other.id)
    end
  end
end
