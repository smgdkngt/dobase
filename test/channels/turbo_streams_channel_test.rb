# frozen_string_literal: true

require "test_helper"

# A chat's messages go over Turbo::StreamsChannel, which a gem brings. Its signed
# stream name is printed in the chat's page and never expires, so the channel has to
# ask, like the app's own, whether whoever listens may open the chat.
class TurboStreamsChannelTest < ActionCable::Channel::TestCase
  tests Turbo::StreamsChannel

  setup do
    chat_type = ToolType.find_by(slug: "chat") || ToolType.create!(slug: "chat", name: "Chat", icon: "message-circle")
    @tool = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: users(:one))
    @chat = @tool.chat
    @tool.collaborators.create!(user: users(:two), role: "collaborator")
  end

  test "a collaborator hears the chat" do
    stub_connection current_user: users(:two)
    subscribe signed_stream_name: signed(@chat)

    assert subscription.confirmed?
    assert_has_stream Turbo::StreamsChannel.send(:stream_name_from, @chat)
  end

  test "someone removed from the chat no longer hears it with the name they were given" do
    name = signed(@chat)
    @tool.collaborators.find_by(user: users(:two)).destroy!

    stub_connection current_user: users(:two)
    subscribe signed_stream_name: name

    assert subscription.rejected?
    assert_empty subscription.streams
  end

  test "someone who never had the chat doesn't hear it" do
    stub_connection current_user: users(:with_otp)
    subscribe signed_stream_name: signed(@chat)

    assert subscription.rejected?
  end

  test "a deleted chat tool is heard by nobody" do
    @tool.update!(deleted_at: Time.current)

    stub_connection current_user: users(:one)
    subscribe signed_stream_name: signed(@chat)

    assert subscription.rejected?
  end

  test "a stream that isn't a single chat is refused, signed or not" do
    stub_connection current_user: users(:one)

    [ signed(@tool), signed([ @chat, :extra ]), signed("anything"), "unsigned" ].each do |name|
      subscribe signed_stream_name: name
      assert subscription.rejected?, "#{Turbo::StreamsChannel.verified_stream_name(name).inspect} was let in"
    end
  end

  test "a chat that is gone is heard by nobody" do
    name = signed(@chat)
    @tool.destroy!

    stub_connection current_user: users(:one)
    subscribe signed_stream_name: name

    assert subscription.rejected?
  end

  test "a name that is missing or isn't text is refused without an error" do
    stub_connection current_user: users(:one)

    [ nil, "", 123, { "a" => 1 }, [ "x" ] ].each do |name|
      subscribe signed_stream_name: name
      assert subscription.rejected?, "#{name.inspect} was let in"
    end
  end

  private
    def signed(streamables)
      Turbo::StreamsChannel.signed_stream_name(streamables)
    end
end
