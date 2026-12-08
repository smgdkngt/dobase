# frozen_string_literal: true

require "application_system_test_case"

class DocumentViewerTest < ApplicationSystemTestCase
  test "a crafted editor name in the lock status renders as text, not markup" do
    user = users(:one)
    document = docs_documents(:meeting_notes)
    sign_in_as(user)
    visit tool_docs_document_path(document.tool, document)
    wait_for_turbo
    wait_for_stimulus "document-viewer"

    page.execute_script(<<~JS)
      const el = document.querySelector("[data-controller~='document-viewer']")
      const controller = window.Stimulus.getControllerForElementAndIdentifier(el, "document-viewer")
      controller.showLocked('<img src=x onerror="window.__xss = true">Evil Editor')
    JS

    assert_no_selector "[data-document-viewer-target='lockStatus'] img"
    assert_nil page.evaluate_script("window.__xss")
    assert_text "Evil Editor is editing"
  end

  test "someone else in the editor is shown, and you can still join them" do
    document = docs_documents(:shared_notes)
    document.update_columns(locked_by_id: users(:two).id, locked_at: Time.current)
    sign_in_as users(:one)
    visit tool_docs_document_path(document.tool, document)
    wait_for_stimulus "document-viewer"

    assert_selector "[data-document-viewer-target='lockStatus']", text: "#{users(:two).name} is editing"
    assert_edit_open(document)

    edit_link(document).click
    assert_current_path edit_tool_docs_document_path(document.tool, document)
  end

  test "someone opening the editor while you read doesn't take your Edit button away" do
    document = docs_documents(:shared_notes)
    sign_in_as users(:one)
    visit tool_docs_document_path(document.tool, document)
    wait_for_stimulus "document-viewer"
    assert_no_selector "[data-document-viewer-target='lockStatus']"

    # Said again until the page's subscription is there to hear it
    assert_eventually do
      DocumentChannel.broadcast_to(document, { type: "locked", user_name: users(:two).name, user_id: users(:two).id })
      page.has_selector?("[data-document-viewer-target='lockStatus']", text: "#{users(:two).name} is editing", wait: 0.5)
    end
    assert_edit_open(document)

    # Your own editor, in another tab, is nobody else
    DocumentChannel.broadcast_to(document, { type: "locked", user_name: users(:one).name, user_id: users(:one).id })
    assert_no_selector "[data-document-viewer-target='lockStatus']"
    assert_edit_open(document)
  end

  test "your own editor open elsewhere isn't someone else editing" do
    document = docs_documents(:shared_notes)
    document.update_columns(locked_by_id: users(:one).id, locked_at: Time.current)
    sign_in_as users(:one)
    visit tool_docs_document_path(document.tool, document)
    wait_for_stimulus "document-viewer"

    within(".tool-topbar") { assert_no_text "is editing" }
    assert_edit_open(document)
  end

  test "markdown created, appended, and edited through the API renders formatted in the viewer" do
    user = users(:one)
    document = docs_documents(:meeting_notes)
    document.update!(content: Markdown.to_html("# Minutes\n\n- Ship the **API**", document: true))

    sign_in_as user
    visit tool_docs_document_path(document.tool, document)
    wait_for_stimulus "document-viewer"

    within "[data-document-viewer-target='content']" do
      assert_selector "h1", text: "Minutes"
      assert_selector "ul li strong", text: "API"
    end

    document.update!(content: document.append_html(Markdown.to_html("- Add *Markdown* support\n\n- [ ] Check broadcast", document: true)))
    assert_eventually do
      document.broadcast_content_update
      page.has_selector?("[data-document-viewer-target='content'] li em", text: "Markdown", wait: 0.5)
    end
    assert_selector "[data-document-viewer-target='content'] li[data-type='taskItem'] input[type='checkbox'][disabled]"

    document.update!(content: document.replace_content(replace: "support", with: "**support**", format: "markdown"))
    assert_eventually do
      document.broadcast_content_update
      page.has_selector?("[data-document-viewer-target='content'] li strong", text: "support", wait: 0.5)
    end
  end

  test "viewer actions menu copies link, copies markdown, offers downloads, and triggers print" do
    document = docs_documents(:meeting_notes)
    document.update!(title: "Client Notes", content: "<h2>Summary</h2><p>Ready to share</p>")
    sign_in_as users(:one)

    visit tool_docs_document_path(document.tool, document)
    wait_for_turbo
    wait_for_stimulus "document-actions"

    page.execute_script(<<~JS)
      window.__copied = null
      window.__printed = false
      window.__markedDuringPrint = false
      Object.defineProperty(navigator, "clipboard", {
        value: { writeText: (text) => { window.__copied = text; return Promise.resolve() } },
        configurable: true
      })
      window.print = () => {
        window.__printed = true
        window.__markedDuringPrint = Boolean(document.querySelector("[data-document-printable][data-printing]"))
      }
    JS

    find("button[aria-label='More actions']").click
    within "[data-document-actions-target='menu']" do
      assert_selector "a[download='Client Notes.md']", text: "Download as Markdown"
      assert_selector "a[download='Client Notes.html']", text: "Download as HTML"
      find("[role='menuitem']", text: "Copy link").click
    end
    assert_eventually { page.evaluate_script("window.__copied")&.end_with?(tool_docs_document_path(document.tool, document)) }

    find("button[aria-label='More actions']").click
    find("[data-document-actions-target='menu'] [role='menuitem']", text: "Copy as Markdown").click
    assert_eventually { page.evaluate_script("window.__copied") == "# Client Notes\n\n## Summary\n\nReady to share\n" }

    find("button[aria-label='More actions']").click
    find("[data-document-actions-target='menu'] [role='menuitem']", text: "Print").click
    assert page.evaluate_script("window.__printed")
    assert page.evaluate_script("window.__markedDuringPrint")
    assert_selector "[data-document-printable][data-printing]"
    page.execute_script("window.dispatchEvent(new Event('afterprint'))")
    assert_no_selector "[data-document-printable][data-printing]"
  end

  test "viewer table of contents shows for multi-heading documents and updates on narrow and wide viewports" do
    document = docs_documents(:meeting_notes)
    document.update!(content: "<h1>One heading only</h1><p>Short doc</p>")
    sign_in_as users(:one)
    original_size = page.current_window.size

    begin
      page.current_window.resize_to(1800, 900)
      visit tool_docs_document_path(document.tool, document)
      wait_for_turbo
      wait_for_stimulus "document-toc"

      assert_no_selector "[data-document-toc-target='rail']:not([hidden])"
      assert_no_selector "[data-document-toc-target='toggle']:not([hidden])"

      document.update!(content: "<h1>Introduction</h1><p>Start</p><h2>Milestones</h2><p>Middle</p><h3>Risks</h3><p>End</p>")
      visit tool_docs_document_path(document.tool, document)
      wait_for_turbo
      wait_for_stimulus "document-toc"

      within "[data-document-toc-target='rail']" do
        assert_selector "button[data-toc-depth='0']", text: "Introduction"
        assert_selector "button[data-toc-depth='1']", text: "Milestones"
        assert_selector "button[data-toc-depth='2']", text: "Risks"
      end

      page.current_window.resize_to(800, 900)
      find("button[aria-label='Table of contents']").click
      within "[data-document-toc-target='popover']" do
        assert_selector "button", text: "Introduction"
        assert_selector "button", text: "Milestones"
        assert_selector "button", text: "Risks"
      end
    ensure
      page.current_window.resize_to(*original_size)
    end
  end

  test "in a wide window the documents are listed beside the open one, and the arrows go between them" do
    document = docs_documents(:meeting_notes)
    other = docs_documents(:project_plan)
    document.update!(content: "<h1>Introduction</h1>" + "<p>A line to read on.</p>" * 80)
    sign_in_as users(:one)
    visit tool_docs_document_path(document.tool, document)
    wait_for_stimulus "docs-split"

    assert_selector ".docs-list-pane a[aria-current='page']", text: document.title
    assert_no_selector "a[aria-label='Back']"
    assert_selector ".tool-topbar-crumb a[href='#{tool_docs_path(document.tool)}']", text: document.tool.name

    find(".docs-list-pane a[aria-current='page']").send_keys(:right)
    assert_equal "region", page.evaluate_script("document.activeElement.getAttribute('role')")
    page.send_keys(:down, :down)
    assert_operator page.evaluate_script("document.querySelector('.docs-reader').scrollTop"), :>, 0
    page.send_keys(:left)
    assert_equal "page", page.evaluate_script("document.activeElement.getAttribute('aria-current')")

    within(".docs-list-pane") { click_on other.title }
    assert_selector ".docs-list-pane a[aria-current='page']", text: other.title
    assert_selector ".document-view", text: other.content.to_plain_text.split.first
  end

  test "a printed document leaves the list out" do
    document = docs_documents(:meeting_notes)
    sign_in_as users(:one)
    visit tool_docs_document_path(document.tool, document)
    wait_for_stimulus "docs-split"
    assert_selector ".docs-list-pane", visible: true

    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", media: "print")
    assert page.evaluate_script("matchMedia('print').matches"), "The page isn't printing"
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('.docs-list-pane')).display")
    assert_equal "block", page.evaluate_script("getComputedStyle(document.querySelector('.docs-reader')).display")
  ensure
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", media: "")
  end

  test "the printed documents list is the list, not the place to read one in" do
    tool = docs_documents(:meeting_notes).tool
    sign_in_as users(:one)
    visit tool_docs_path(tool)
    assert_selector ".docs-reader", text: "Pick a document to read it here."

    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", media: "print")
    assert page.evaluate_script("matchMedia('print').matches"), "The page isn't printing"
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('.docs-reader')).display")
    assert_equal "block", page.evaluate_script("getComputedStyle(document.querySelector('.docs-list-pane')).display")
    assert_selector ".docs-list-pane .docs-row", text: "Meeting Notes"
  ensure
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", media: "")
  end

  test "in a narrow window a document is its own page again, with the arrow back" do
    document = docs_documents(:meeting_notes)
    sign_in_as users(:one)
    page.current_window.resize_to(700, 900)
    visit tool_docs_path(document.tool)
    assert_no_selector ".docs-reader"
    click_on document.title, match: :first

    assert_selector ".document-view", text: document.content.to_plain_text.split.first
    assert_no_selector ".docs-list-pane"
    find("a[aria-label='Back']").click
    assert_selector ".docs-row", text: document.title
  end

  private

  def edit_link(document)
    find("a[href='#{edit_tool_docs_document_path(document.tool, document)}']")
  end

  def assert_edit_open(document)
    link = edit_link(document)
    assert_nil link[:"aria-disabled"]
    assert_not_includes link[:class], "pointer-events-none"
  end

  def assert_eventually(timeout: 5)
    deadline = Time.current + timeout
    sleep 0.1 until yield || Time.current > deadline
    assert yield, "condition wasn't met within #{timeout} seconds"
  end
end
