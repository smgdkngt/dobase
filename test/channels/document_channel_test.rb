# frozen_string_literal: true

require "test_helper"

class DocumentChannelTest < ActionCable::Channel::TestCase
  setup do
    @document = docs_documents(:meeting_notes)
  end

  test "someone on the tool listens to the document they are reading" do
    stub_connection current_user: users(:one)

    subscribe document_id: @document.id

    assert subscription.confirmed?
    assert_has_stream_for @document
  end

  test "someone who can't reach the tool is turned away" do
    stub_connection current_user: User.create!(first_name: "Out", last_name: "Sider",
      email_address: "outsider-doc@example.com", password: "password123")

    subscribe document_id: @document.id

    assert subscription.rejected?
  end

  test "a saved document goes out to everyone reading it with sanitized HTML and disabled checkboxes" do
    @document.update!(
      content: <<~HTML
        <table><tbody><tr><th colspan="2"><p>Task</p></th></tr><tr><td><p>Build</p></td><td><p>Done</p></td></tr></tbody></table>
        <ul data-type="taskList">
          <li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked" name="evil" value="1" form="f"><span></span></label><div><p>Shipped</p></div></li>
          <li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Next</p></div></li>
        </ul>
        <p><input type="checkbox"><input type="text" value="nope"></p>
        <script>alert(1)</script>
        <img src="x" onerror="alert(2)">
      HTML
    )

    broadcasts = capture_broadcasts(DocumentChannel.broadcasting_for(@document)) do
      @document.broadcast_content_update
    end

    assert_equal 1, broadcasts.size
    payload = broadcasts.first
    assert_equal "content_updated", payload["type"]
    html = payload["content_html"]

    parsed = Nokogiri::HTML5.fragment(html)
    assert_equal 1, parsed.css('.rich-text-content table th[colspan="2"]').size
    assert_equal 2, parsed.css('.rich-text-content ul[data-type="taskList"] > li[data-type="taskItem"]').size

    checkboxes = parsed.css('input[type="checkbox"]')
    assert_equal 2, checkboxes.size
    assert checkboxes.all? { |cb| cb.key?("disabled") }
    assert checkboxes.none? { |cb| cb.key?("name") || cb.key?("value") || cb.key?("form") }
    assert checkboxes.first.key?("checked")
    assert_not checkboxes.last.key?("checked")

    assert_empty parsed.css('input[type="text"], script, [onerror]')
    assert_not_includes html, "alert("
  end
end
