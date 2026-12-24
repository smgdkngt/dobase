# frozen_string_literal: true

require "test_helper"

# Every way a session ends closes the connections of that person's pages
# (Session#reconnect_pages)
class EndedSessionsTest < ActionDispatch::IntegrationTest
  include ActionCable::TestHelper

  setup do
    @user = users(:one)
    @other = @user.sessions.create!(user_agent: "elsewhere", ip_address: "127.0.0.1")
    @pages = ActionCable.server.remote_connections.where(current_user: @user, access_token: nil).send(:internal_channel)
    sign_in_as @user
  end

  {
    "signing out" => ->(_) { delete session_path },
    "ending another session" => ->(test) { delete session_path, params: { id: test.other.id } },
    "signing out everywhere else" => ->(_) { delete profile_other_sessions_path },
    "a new password" => ->(_) { patch profile_path, params: { user: { password: "another-one", password_confirmation: "another-one", current_password: "password" } } },
    "a password reset" => ->(test) { patch password_path(test.user.password_reset_token), params: { password: "another-one", password_confirmation: "another-one" } },
    "deleting the account" => ->(_) { delete profile_path, params: { password: "password" } }
  }.each do |name, ending|
    test "#{name} closes the pages' connections" do
      before = @user.sessions.count
      assert_operator closings { instance_exec(self, &ending) }, :>=, 1
      assert_operator Session.where(id: [ @other.id, *@user.sessions.ids ]).count, :<, before
    end
  end

  attr_reader :other, :user

  private

  def closings
    earlier = broadcasts(@pages).size
    yield
    broadcasts(@pages).drop(earlier).count { |said| said.include?("disconnect") }
  end
end
