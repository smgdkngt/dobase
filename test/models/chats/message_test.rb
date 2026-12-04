# frozen_string_literal: true

require "test_helper"
require "turbo/broadcastable/test_helper"

module Chats
  class MessageTest < ActiveSupport::TestCase
    include Turbo::Broadcastable::TestHelper

    setup do
      @user = users(:one)
      chat_type = ToolType.find_or_create_by!(slug: "chat") { |type| type.name = "Chat"; type.icon = "message-circle"; type.enabled = true }
      @chat = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: @user).chat
    end

    test "a message right after one by the same person continues it" do
      first = @chat.messages.create!(user: @user, body: "<p>One</p>")
      second = @chat.messages.create!(user: @user, body: "<p>Two</p>")

      assert_not first.continuation?
      assert second.continuation?
    end

    test "a message after someone else's, or much later, starts a new group" do
      @chat.tool.collaborators.create!(user: users(:two), role: "collaborator")
      @chat.messages.create!(user: @user, body: "<p>One</p>", created_at: 10.minutes.ago)
      later = @chat.messages.create!(user: @user, body: "<p>Two</p>")
      theirs = @chat.messages.create!(user: users(:two), body: "<p>Three</p>")

      assert_not later.continuation?
      assert_not theirs.continuation?
    end

    test "a new message in a run arrives without its author's name again" do
      @chat.messages.create!(user: @user, body: "<p>One</p>")

      streams = capture_turbo_stream_broadcasts(@chat) { @chat.messages.create!(user: @user, body: "<p>Two</p>") }

      assert_equal "append", streams.sole["action"]
      assert continuation?(streams.sole)
    end

    test "the first message of a run arrives with its author's name" do
      streams = capture_turbo_stream_broadcasts(@chat) { @chat.messages.create!(user: @user, body: "<p>One</p>") }

      assert_not continuation?(streams.sole)
    end

    test "editing a message in the middle of a run keeps it a continuation for everyone" do
      @chat.messages.create!(user: @user, body: "<p>One</p>")
      second = @chat.messages.create!(user: @user, body: "<p>Two</p>")

      streams = capture_turbo_stream_broadcasts(@chat) { second.update!(body: "<p>Two, fixed</p>", edited_at: Time.current) }

      assert_equal "replace", streams.sole["action"]
      assert continuation?(streams.sole)
    end

    test "editing the first message of a run keeps its author's name" do
      first = @chat.messages.create!(user: @user, body: "<p>One</p>")
      @chat.messages.create!(user: @user, body: "<p>Two</p>")

      streams = capture_turbo_stream_broadcasts(@chat) { first.update!(body: "<p>One, fixed</p>", edited_at: Time.current) }

      assert_not continuation?(streams.sole)
    end

    # A broadcast is rendered once, in the zone of whoever caused it, for
    # everyone in the chat: the time has to be one the browser can redraw.
    test "an older message that is edited says when in a time the browser redraws" do
      old = @chat.messages.create!(user: @user, body: "<p>Last week</p>", created_at: 6.days.ago)
      yesterday = @chat.messages.create!(user: @user, body: "<p>Yesterday</p>", created_at: 30.hours.ago)

      [ old, yesterday ].each do |message|
        stream = capture_turbo_stream_broadcasts(@chat) { message.update!(body: "<p>Fixed</p>", edited_at: Time.current) }.sole

        time = Nokogiri::HTML5.fragment(stream.at("template").inner_html).at_css("time[data-controller='local-time']")
        assert_equal message.created_at.utc.iso8601, time["datetime"]
      end
    end

    test "a message from someone reading in Persian is broadcast without Persian" do
      @chat.tool.collaborators.create!(user: users(:two), role: "collaborator")
      @chat.messages.create!(user: users(:two), body: "<p>Before</p>", created_at: 3.days.ago)

      streams = I18n.with_locale(:fa) do
        capture_turbo_stream_broadcasts(@chat) do
          message = @chat.messages.create!(user: @user, body: "<p>Hello</p>")
          message.update!(body: "<p>Hello again</p>", edited_at: Time.current)
          message.reactions.create!(user: users(:two), emoji: "👍")
        end
      end

      assert_equal %w[append replace replace], streams.map { |stream| stream["action"] }
      named = streams.map do |stream|
        html = stream.at("template").inner_html
        assert_no_match(/\p{Arabic}/, html)
        words = html.scan(/data-words="([^"]*)"/).map { |(json)| JSON.parse(CGI.unescapeHTML(json)) }
        assert words.any?
        words.flat_map(&:values).each do |text, _values|
          assert I18n.t(text, scope: :js, locale: :fa, separator: Translation::SEPARATOR, default: nil), "Add #{text} to config/locales/fa/js.yml"
        end
        words
      end
      assert_includes named.first, { "aria-label" => [ "Message from %{name}", { "name" => @user.name } ] }
    end

    test "a message is broadcast in English, whoever's request drew it" do
      old = @chat.messages.create!(user: @user, body: "<p>Old</p>", created_at: 3.days.ago)

      stream = I18n.with_locale(:fa) do
        capture_turbo_stream_broadcasts(@chat) { old.update!(body: "<p>Old, fixed</p>", edited_at: Time.current) }.sole
      end

      message = Nokogiri::HTML5.fragment(stream.at("template").inner_html)
      assert_equal "Message from #{@user.name}", message.at_css("[data-message-id]")["aria-label"]
      time = message.at_css("time[data-local-time-day-value]")
      assert_match(/\A[A-Z][a-z]{2} \d{1,2}(, \d{4})?, \d{1,2}:\d{2} [AP]M\z/, time.text)
    end

    test "strips trailing empty paragraphs including bare p tags" do
      message = @chat.messages.create!(user: @user, body: "<p>Hello</p><p><br></p><p></p>")
      assert_equal "<p>Hello</p>", message.body.body.to_html.strip

      blank = @chat.messages.new(user: @user, body: "<p></p>")
      assert_not blank.valid?
    end

    private

    # A continuation has no header; it shows its time, without AM or PM, on hover instead
    def continuation?(stream)
      message = Nokogiri::HTML5.fragment(stream.at("template").inner_html)
      message.at_css("time[data-local-time-period-value='false']").present?
    end
  end
end
