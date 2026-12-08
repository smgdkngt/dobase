# frozen_string_literal: true

require "test_helper"

module Tools
  class ChatsControllerTest < ActionDispatch::IntegrationTest
    setup do
      @user = users(:one)
      @other = users(:two)
      chat_type = ToolType.find_or_create_by!(slug: "chat") { |t| t.name = "Chat"; t.icon = "message-circle" }
      @tool = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: @user)
      @tool.collaborators.create!(user: @other, role: "collaborator")
      @chat = @tool.chat
      sign_in_as @user
    end

    test "returning to unread messages shows the New divider before the first unread message and then marks read" do
      first = @chat.messages.create!(user: @other, body: "<p>Already read</p>", created_at: 2.minutes.ago)
      @chat.mark_as_read_for!(@user)
      unread_one = @chat.messages.create!(user: @other, body: "<p>First unread</p>", created_at: 1.minute.ago)
      unread_two = @chat.messages.create!(user: @other, body: "<p>Second unread</p>")

      get tool_chat_path(@tool)

      assert_response :success
      assert_select ".chat-unread-divider[role='separator'][aria-label='Unread messages']", count: 1 do
        assert_select ".chat-unread-divider-label", text: "New"
      end

      doc = Nokogiri::HTML5(response.body)
      nodes = doc.css(".chat-unread-divider, .chat-message[data-message-id]")
      order = nodes.map { |node| node["data-message-id"] ? node["data-message-id"].to_i : :divider }
      assert_equal [ first.id, :divider, unread_one.id, unread_two.id ], order

      unread_el = doc.at_css(".chat-message[data-message-id='#{unread_one.id}']")
      assert unread_el.at_css(".avatar"), "expected the first unread message after the divider to show its author header"

      assert_equal 0, @chat.unread_count_for(@user)

      get tool_chat_path(@tool)
      assert_response :success
      assert_select ".chat-unread-divider", count: 0
    end

    test "returning when the first unread message is older than the newest page opens around it with the New divider" do
      read_before = @chat.messages.create!(user: @other, body: "<p>Last read</p>", created_at: 400.minutes.ago)
      @chat.mark_as_read_for!(@user)
      count = ::Chats::Chat::MESSAGES_PER_PAGE + 15
      ::Chats::Message.insert_all(
        count.times.map { |i| { chat_id: @chat.id, user_id: @other.id, created_at: (300 - i).minutes.ago, updated_at: Time.current } }
      )
      unread_messages = @chat.messages.chronological.after(read_before).to_a
      first_unread = unread_messages.first

      get tool_chat_path(@tool)

      assert_response :success
      assert_select ".chat-unread-divider[role='separator'][aria-label='Unread messages']", count: 1
      assert_select "[data-message-id='#{read_before.id}']"
      assert_select "[data-message-id='#{first_unread.id}']"
      assert_select "[data-message-id='#{unread_messages.last.id}']"
      assert_select ".chat-jump-newest", count: 0

      doc = Nokogiri::HTML5(response.body)
      nodes = doc.css(".chat-unread-divider, .chat-message[data-message-id]")
      order = nodes.map { |node| node["data-message-id"] ? node["data-message-id"].to_i : :divider }
      divider_index = order.index(:divider)
      assert_equal [ read_before.id, :divider, first_unread.id ], order[divider_index - 1, 3]
    end

    test "returning when more than a full window is unread opens around the first unread and offers Jump to newest" do
      ::Chats::Message.insert_all(
        30.times.map { |i| { chat_id: @chat.id, user_id: @other.id, created_at: (500 - i).minutes.ago, updated_at: Time.current } }
      )
      @chat.mark_as_read_for!(@user)
      last_read = @chat.messages.recent.first
      unread_count = ::Chats::Chat::MAX_MESSAGES_PER_PAGE + 20
      ::Chats::Message.insert_all(
        unread_count.times.map { |i| { chat_id: @chat.id, user_id: @other.id, created_at: (300 - i).minutes.ago, updated_at: Time.current } }
      )
      unread_messages = @chat.messages.chronological.after(last_read).to_a
      first_unread = unread_messages.first
      all_before = @chat.messages.chronological.before(first_unread).to_a

      get tool_chat_path(@tool)

      assert_response :success
      assert_select ".chat-unread-divider", count: 1
      assert_select "[data-message-id='#{first_unread.id}']"
      assert_select "[data-message-id='#{unread_messages.last.id}']", count: 0
      assert_select ".chat-jump-newest a[href='#{tool_chat_path(@tool)}']", text: "Jump to newest"
      assert_select "a.chat-load-older[href='#{tool_chat_messages_path(@tool, before: all_before[-25].id, first_unread_id: first_unread.id)}']"
    end

    test "opening a chat with no prior read receipt or only own messages shows no New divider" do
      @chat.messages.create!(user: @other, body: "<p>First visit</p>")

      get tool_chat_path(@tool)
      assert_response :success
      assert_select ".chat-unread-divider", count: 0

      @chat.messages.create!(user: @user, body: "<p>Only mine</p>")

      get tool_chat_path(@tool)
      assert_response :success
      assert_select ".chat-unread-divider", count: 0
    end

    test "opening a chat on a specific message omits the New divider" do
      target = @chat.messages.create!(user: @other, body: "<p>Earlier</p>", created_at: 2.minutes.ago)
      @chat.mark_as_read_for!(@user)
      @chat.messages.create!(user: @other, body: "<p>Unread</p>")

      get tool_chat_path(@tool, message: target.id)

      assert_response :success
      assert_select ".chat-unread-divider", count: 0
    end

    test "a reply quote renders as a button linking to its original message" do
      original = @chat.messages.create!(user: @other, body: "<p>Original thought</p>", created_at: 2.minutes.ago)
      reply = @chat.messages.create!(user: @user, body: "<p>Agreed</p>", reply_to: original)

      get tool_chat_path(@tool)

      assert_response :success
      assert_select "[data-message-id='#{reply.id}'] button.chat-reply-quote[data-action='click->chat#jumpToMessage'][data-reply-target-id='#{original.id}'][data-reply-target-url='#{tool_chat_path(@tool, message: original.id)}']" do
        assert_select "span", text: @other.name
        assert_select "span", text: "Original thought"
      end
    end

    test "the new messages pill starts hidden" do
      get tool_chat_path(@tool)

      assert_response :success
      assert_select ".chat-new-messages[hidden][data-chat-target='newMessagesPill']" do
        assert_select "button.chat-new-messages-pill[data-action='click->chat#jumpToNewest']" do
          assert_select "span[data-chat-target='newMessagesLabel']"
        end
      end
    end

    test "topbar participants stack renders compact circular faces and overflow counter" do
      4.times do |i|
        extra = User.create!(
          first_name: "Member", last_name: "#{i}",
          email_address: "member-#{i}@example.com", password: "password123"
        )
        @tool.collaborators.create!(user: extra, role: "collaborator")
      end

      get tool_chat_path(@tool)

      assert_response :success
      assert_select "button.tool-audience.tool-audience-shared" do
        assert_select "span.tool-member-face", count: 4
        assert_select "span.tool-member-more", text: "+1"
      end
    end

    test "topbar shows people count and unread count when there are unread messages" do
      @chat.messages.create!(user: @other, body: "<p>Already read</p>", created_at: 2.minutes.ago)
      @chat.mark_as_read_for!(@user)
      @chat.messages.create!(user: @other, body: "<p>First unread</p>", created_at: 1.minute.ago)
      @chat.messages.create!(user: @other, body: "<p>Second unread</p>")

      get tool_chat_path(@tool)

      assert_response :success
      assert_select ".tool-topbar .chat-topbar-count", text: "2 people"
      assert_select ".tool-topbar .chat-topbar-unread", text: "2 new"

      get tool_chat_path(@tool)

      assert_response :success
      assert_select ".tool-topbar .chat-topbar-count", text: "2 people"
      assert_select ".tool-topbar .chat-topbar-unread", count: 0
    end

    test "topbar uses singular person count for a solo chat" do
      @tool.collaborators.where(user: @other).delete_all

      get tool_chat_path(@tool)

      assert_response :success
      assert_select ".tool-topbar .chat-topbar-count", text: "1 person"
      assert_select ".tool-topbar .chat-topbar-unread", count: 0
    end
  end
end
