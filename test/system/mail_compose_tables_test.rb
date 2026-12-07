# frozen_string_literal: true

require "application_system_test_case"

class MailComposeTablesTest < ApplicationSystemTestCase
  setup do
    @tool = tools(:my_mail)
    @draft = mails_messages(:draft_message)
    sign_in_as(users(:one))
  end

  test "a draft with a table opens in the editor with its rows and cells, and is saved with them" do
    @draft.update!(body_html: "<p>Prices:</p><table><thead><tr><th>Item</th><th>Price</th></tr></thead>" \
      "<tbody><tr><td>Apples</td><td>3</td></tr><tr><td colspan=\"2\">Total 3</td></tr></tbody></table><p>Thanks</p>")

    visit new_tool_mail_path(@tool, draft_id: @draft.id)
    wait_for_compose_editor

    within "rhino-editor .trix-content" do
      assert_selector "table tr", count: 3
      assert_selector "table th", count: 2
      assert_selector "table td", count: 3
      assert_selector "td[colspan='2']", text: "Total 3"
    end

    click_on "Save Draft"
    assert_selector "h1", text: "Edit Draft"

    table = Nokogiri::HTML5.fragment(@draft.reload.body_html).at_css("table")
    assert_equal [ [ "Item", "Price" ], [ "Apples", "3" ], [ "Total 3" ] ], table.css("tr").map { |row| row.css("td, th").map { |cell| cell.text.strip } }
    assert_equal "2", table.css("td").last["colspan"]
  end

  test "a table pasted into the editor stays a table" do
    visit new_tool_mail_path(@tool, draft_id: @draft.id)
    wait_for_compose_editor

    page.execute_script(<<~JS)
      const data = new DataTransfer()
      data.setData("text/html", '<table border="1"><tr><td style="color:red">Plan</td><td>Seats</td></tr><tr><td>Team</td><td>5</td></tr></table>')
      data.setData("text/plain", "Plan\\tSeats\\nTeam\\t5")
      document.querySelector("rhino-editor [contenteditable]").dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }))
    JS

    within "rhino-editor .trix-content" do
      assert_selector "table tr", count: 2
      assert_selector "table td", count: 4
      assert_selector "td", text: "Seats"
    end

    click_on "Save Draft"
    assert_selector "h1", text: "Edit Draft"
    assert_equal 4, Nokogiri::HTML5.fragment(@draft.reload.body_html).css("table td").size
  end

  private

  def wait_for_compose_editor
    wait_for_stimulus "compose"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "The editor hasn't started" unless evaluate_script("document.querySelector('rhino-editor').hasInitialized")
    end
    page.evaluate_async_script("requestAnimationFrame(() => requestAnimationFrame(arguments[0]))")
  end
end
