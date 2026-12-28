# frozen_string_literal: true

require "test_helper"

class PresenceChannelTest < ActionCable::Channel::TestCase
  include CacheTestHelper

  setup do
    @tool = tools(:shared_board)
    @user = users(:one)
    ToolPresence.reset!
  end

  test "someone on the tool is let in, and says hello themselves" do
    stub_connection current_user: @user

    # The page says hello once connected, with what it has open and when; a
    # hello from here would carry neither and could arrive after the page's own
    assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
      subscribe tool_id: @tool.id
    end
    assert subscription.confirmed?
    assert_has_stream_for @tool

    assert_broadcast_on(PresenceChannel.broadcasting_for(@tool), here(context: "card:3", hello: true, at: 1789000000000)) do
      perform :announce, context: "card:3", hello: "1", at: "1789000000000"
    end
  end

  test "a page that was drawn before the last change hears of it as it says hello, and only that page" do
    with_a_cache do
      before = @tool.change_mark
      @tool.announce_change
      stub_connection current_user: @user
      subscribe tool_id: @tool.id

      perform :announce, hello: "1", drawn: @tool.change_mark
      perform :announce, hello: "1"
      assert_not_includes transmissions.pluck("type"), "changed"

      perform :announce, hello: "1", drawn: before
      assert_equal({ "type" => "changed", "tool_id" => @tool.id }, transmissions.last)
    end
  end

  test "a page hears of nothing when no change is known" do
    with_a_cache do
      stub_connection current_user: @user
      subscribe tool_id: @tool.id

      perform :announce, hello: "1", drawn: ""
      perform :announce, hello: "1", drawn: "forgotten"
      assert_not_includes transmissions.pluck("type"), "changed"
    end
  end

  test "someone who can't reach the tool is turned away" do
    stub_connection current_user: User.create!(first_name: "Out", last_name: "Sider", email_address: "outsider@example.com", password: "password123")

    subscribe tool_id: @tool.id

    assert subscription.rejected?
  end

  test "an answer to a hello says where you are, without asking back" do
    stub_connection current_user: @user
    subscribe tool_id: @tool.id

    assert_broadcast_on(PresenceChannel.broadcasting_for(@tool), here(context: "card:12", at: 1789000000000)) do
      perform :answer, context: "card:12", at: "1789000000000"
    end
  end

  test "the page says what it has open, not who has it open" do
    stub_connection current_user: @user
    subscribe tool_id: @tool.id

    assert_broadcast_on(PresenceChannel.broadcasting_for(@tool), here(context: nil)) do
      perform :announce, context: "<script>alert(1)</script>", user: { id: users(:two).id, name: "Someone else" }
    end
  end

  test "the last tab to close is the one that says you left" do
    stub_connection current_user: @user
    subscribe tool_id: @tool.id
    ToolPresence.connect(@tool.id, @user.id) # a second tab

    assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
      unsubscribe
    end

    subscribe tool_id: @tool.id
    ToolPresence.reset!
    ToolPresence.connect(@tool.id, @user.id)

    assert_broadcast_on(PresenceChannel.broadcasting_for(@tool), type: "gone", tool_id: @tool.id, user: user_payload) do
      unsubscribe
    end
  end

  test "a face carries the picture of whoever has one, without resizing it first" do
    @user.avatar.attach(io: File.open(Rails.root.join("test/fixtures/files/sample.png")),
      filename: "sample.png", content_type: "image/png")
    stub_connection current_user: @user

    subscribe tool_id: @tool.id
    perform :announce, hello: "1"

    avatar_url = broadcasts(PresenceChannel.broadcasting_for(@tool)).last.then { |message| JSON.parse(message)["user"]["avatar_url"] }
    assert_match %r{\A/rails/active_storage/representations/}, avatar_url
    assert_not @user.avatar.variant(resize_to_fill: [ 200, 200 ]).send(:processed?),
      "the picture should be made when a browser asks for it, not while someone is arriving"
  end

  test "writing a comment is passed on, and only with a proper context" do
    stub_connection current_user: @user
    subscribe tool_id: @tool.id

    assert_broadcast_on(PresenceChannel.broadcasting_for(@tool),
      type: "typing", context: "card:12", tool_id: @tool.id, user: user_payload) do
      perform :typing, context: "card:12"
    end

    assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
      perform :typing, context: "<b>nope</b>"
    end
  end

  private

  def here(context: nil, hello: false, at: nil)
    { type: "here", context: context, hello: hello, at: at, tool_id: @tool.id, user: user_payload }
  end

  def user_payload
    { id: @user.id, name: @user.name, initials: @user.initials, avatar_url: nil, avatar_look: @user.avatar_look }
  end
end
