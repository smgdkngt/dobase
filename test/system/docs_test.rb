# frozen_string_literal: true

require "application_system_test_case"

class DocsTest < ApplicationSystemTestCase
  setup do
    @tool = tools(:my_docs)
    @document = docs_documents(:meeting_notes)
    sign_in_as users(:one)
  end

  test "a document someone else changed since you read it carries a dot, until you read it" do
    collaborators(:one_my_docs).update_columns(created_at: 1.day.ago)
    plan = docs_documents(:project_plan)
    plan.update_columns(updated_by_id: users(:two).id, last_edited_at: 1.minute.ago)

    visit tool_docs_path(@tool)
    within(".docs-row-item[data-document-id='#{plan.id}']") { assert_selector "[data-news-dot]" }
    within(".docs-row-item[data-document-id='#{@document.id}']") { assert_no_selector "[data-news-dot]" }

    find(".docs-row-item[data-document-id='#{plan.id}'] a", match: :first).click
    assert_selector "h1", text: plan.title
    assert_db_change(-> { Docs::Read.exists?(user: users(:one), document: plan) })

    visit tool_docs_path(@tool)
    within(".docs-row-item[data-document-id='#{plan.id}']") { assert_no_selector "[data-news-dot]" }
  end

  test "text typed just before leaving the editor is saved" do
    visit edit_tool_docs_document_path(@tool, @document)
    wait_for_turbo
    wait_for_stimulus "document-editor"

    editor.send_keys(:end, " Written at the last second")
    # Leave well within the two-second autosave delay
    find(".sidebar a", text: "My Files").click
    assert_selector "h1", text: "My Files"

    assert_eventually { @document.reload.content.to_plain_text.include?("Written at the last second") }
  end

  test "typing an address in the editor's link box doesn't set off shortcuts" do
    visit edit_tool_docs_document_path(@tool, @document)
    wait_for_turbo
    wait_for_stimulus "document-editor"
    wait_for_stimulus "hotkey", "[data-hotkey='b']"
    wait_for_stimulus "keyboard-shortcuts"

    toolbar = find("rhino-editor").shadow_root
    toolbar.find("[part~='toolbar__button--link']", match: :first).click
    address = toolbar.find("input[part~='link-dialog__input']")
    # b opens the notifications and ? the list of shortcuts, outside a field
    address.send_keys("b?")

    assert_equal "b?", address.value
    assert_no_selector "dialog[open]"
    assert_no_selector "#sidebar-notifications:popover-open"

    # Cmd/Ctrl+K still opens the command palette from there
    mod = evaluate_script("navigator.platform").match?(/Mac|iP/) ? :meta : :control
    address.send_keys([ mod, "k" ])
    assert_selector "dialog[data-controller='command-palette'][open]"
  end

  test "the editor shows its own placeholder" do
    visit edit_tool_docs_document_path(@tool, docs_documents(:empty_document))
    wait_for_turbo

    assert_selector "[data-document-editor-target='editor'] .ProseMirror [data-placeholder='Start writing...']"
  end

  test "two people write in the same document at once and both see everything" do
    tool = tools(:shared_docs)
    document = docs_documents(:shared_notes)
    visit edit_tool_docs_document_path(tool, document)
    wait_for_stimulus "document-editor"
    editor.send_keys(:end, "One writes here.")

    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      page.execute_script("Turbo.visit('#{Rails.application.routes.url_helpers.edit_tool_docs_document_path(tools(:shared_docs), docs_documents(:shared_notes))}')")
      wait_for_stimulus "document-editor"
      # What the other one typed arrives without a reload
      assert_selector ".ProseMirror", text: "One writes here."
      editor.send_keys(:end, " Two writes here.")
    end

    assert_selector ".ProseMirror", text: "One writes here. Two writes here."
    assert_eventually { document.reload.content.to_plain_text.include?("Two writes here.") }
  end

  test "you can see where the other one is typing" do
    tool = tools(:shared_docs)
    document = docs_documents(:shared_notes)
    visit edit_tool_docs_document_path(tool, document)
    wait_for_stimulus "document-editor"

    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      page.execute_script("Turbo.visit('#{Rails.application.routes.url_helpers.edit_tool_docs_document_path(tools(:shared_docs), docs_documents(:shared_notes))}')")
      wait_for_stimulus "document-editor"
      editor.send_keys(:end, "Typing")
    end

    assert_selector ".collaboration-carets__caret"
    assert_selector ".collaboration-carets__label", text: users(:two).name, visible: :all
  end

  test "you see where someone already in the document is, as soon as you open it" do
    tool = tools(:shared_docs)
    document = docs_documents(:shared_notes)
    visit edit_tool_docs_document_path(tool, document)
    wait_for_stimulus "document-editor"
    editor.send_keys(:end, "Here")

    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      page.execute_script("Turbo.visit('#{Rails.application.routes.url_helpers.edit_tool_docs_document_path(tools(:shared_docs), docs_documents(:shared_notes))}')")
      wait_for_stimulus "document-editor"

      # Without the first one moving: well before their page's own refresh
      assert_selector ".collaboration-carets__label", text: users(:one).name, wait: 5
      # The name steps out of the way after a moment...
      assert_no_selector ".collaboration-carets__label", text: users(:one).name, wait: 6
    end

    editor.send_keys(" and there")

    # ...and shows again when they move
    using_session("colleague") do
      assert_selector ".collaboration-carets__label", text: users(:one).name
    end
  end

  test "mentioning a colleague in a document tells them" do
    tool = tools(:shared_docs)
    document = docs_documents(:shared_notes)
    visit edit_tool_docs_document_path(tool, document)
    wait_for_stimulus "document-editor"

    editor.send_keys(:end, "Over to @Us")
    find(".mention-suggestion-item", text: users(:two).name).click

    assert_selector "[data-document-editor-target='editor'] .mention", text: "@#{users(:two).name}"
    # The mention is sent from the page, after the pick; a busy machine takes its time
    assert_eventually(timeout: 10) { users(:two).notifications.reload.any? { |n| n.message == "User One mentioned you in Shared Notes" } }
  end

  test "text written through the API takes the place of what an open editor shows, and stays" do
    document = docs_documents(:shared_notes)
    open_editor document
    editor.send_keys(:end, "Typed in the editor.")
    assert_eventually { document.updates.where("length(data) > 0").exists? }

    assert_equal "200", write_through_the_api(document, "<p>Written through the API.</p>").code

    assert_selector ".ProseMirror", text: "Written through the API."
    assert_no_selector ".ProseMirror", text: "Typed in the editor."
    wait_for_stimulus "document-editor"
    editor.send_keys(:end, " And on from there.")
    assert_eventually { document.reload.content.to_plain_text == "Written through the API. And on from there." }

    # Whoever opens it next joins that text, not the remains of the copy before it
    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      open_editor document
      assert_selector ".ProseMirror", text: "Written through the API. And on from there."
    end
  end

  test "an editor back from being offline finds its text replaced, and shows the new one" do
    document = docs_documents(:shared_notes)
    open_editor document
    editor.send_keys(:end, "Typed in the editor.")
    assert_eventually { document.reload.content.to_plain_text == "Typed in the editor." }

    cut_the_line document
    assert_equal "200", write_through_the_api(document, "<p>Written through the API.</p>").code
    restore_the_line

    assert_selector ".ProseMirror", text: "Written through the API."
    assert_no_selector ".ProseMirror", text: "Typed in the editor."
    assert_equal "Written through the API.", document.reload.content.to_plain_text

    wait_for_stimulus "document-editor"
    editor.send_keys(:end, " And on from there.")

    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      open_editor document
      assert_selector ".ProseMirror", text: "Written through the API. And on from there."
    end
  end

  test "what is typed while the connection is down reaches the others when it is back" do
    document = docs_documents(:shared_notes)
    open_editor document
    editor.send_keys(:end, "Before.")

    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      open_editor document
      assert_selector ".ProseMirror", text: "Before."
    end

    cut_the_line document
    editor.send_keys(:end, " During.")
    assert_changes_sent
    restore_the_line
    assert_eventually { DocumentPresence.connections(document.id, users(:one).id) == 1 }
    editor.send_keys(:end, " After.")

    using_session("colleague") do
      assert_selector ".ProseMirror", text: "Before. During. After."
    end

    # And whoever opens the document later can read all of it
    using_session("latecomer") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      open_editor document
      assert_selector ".ProseMirror", text: "Before. During. After."
    end
  end

  test "renaming a document before its text has arrived keeps the text" do
    document = docs_documents(:shared_notes)
    document.update!(content: "<p>Notes that have to stay</p>")
    visit tool_docs_path(document.tool)
    wait_for_turbo

    cut_the_line
    open_editor document
    fill_in "Document title", with: "Renamed"
    find("body").click

    assert_eventually { document.reload.title == "Renamed" }
    assert_equal "Notes that have to stay", document.content.to_plain_text

    # Nothing can be typed over a text that isn't there yet either
    assert_selector "[data-document-editor-target='editor'][inert]"
    assert_selector "[data-document-editor-target='saveIndicator']", text: "Connecting..."

    restore_the_line
    assert_selector ".ProseMirror", text: "Notes that have to stay"
    assert_selector "[data-document-editor-target='editor']:not([inert])"
    assert_no_selector "[data-document-editor-target='saveIndicator']", text: "Connecting..."
  end

  test "the saved text still lands in an editor that takes its time starting" do
    document = docs_documents(:shared_notes)
    document.update!(content: "<p>Notes that have to stay</p>")
    visit tool_docs_path(document.tool)
    wait_for_turbo

    # As in a tab opened in the background, where timers run late
    page.execute_script(<<~JS)
      const editor = customElements.get("rhino-editor").prototype
      const start = editor.startEditor
      editor.startEditor = function () { setTimeout(() => start.call(this), 1500) }
    JS
    open_editor document

    assert_selector ".ProseMirror", text: "Notes that have to stay"
    assert_eventually { document.updates.where("length(data) > 0").exists? }
  end

  test "a pile of changes merged by a browser still holds all of them" do
    document = docs_documents(:shared_notes)

    stub_const(DocumentSyncChannel, :COMPACT_AFTER, 3) do
      open_editor document
      %w[One Two Three Four].each do |word|
        stored = document.updates.count
        editor.send_keys(:end, " #{word}")
        assert_eventually { document.updates.count > stored }
      end

      using_session("colleague") do
        sign_in_as users(:two)
        assert_selector "aside.sidebar"
        open_editor document
        assert_selector ".ProseMirror", text: "One Two Three Four"
        assert_eventually { document.updates.count == 1 }
      end
    end

    editor.send_keys(:end, " Five")

    using_session("latecomer") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      open_editor document
      assert_selector ".ProseMirror", text: "One Two Three Four Five"
    end
  end

  test "a document two people have open stays open when the first of them leaves" do
    document = docs_documents(:shared_notes)
    open_editor document
    # The page is there before its line is: whoever is on it first has the sign
    assert_eventually { document.reload.locked_by == users(:one) }

    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      open_editor document
    end
    assert_equal users(:one), document.reload.locked_by

    page.execute_script("Turbo.visit('#{tools_path}')")
    assert_current_path tools_path

    assert_eventually { document.reload.locked_by == users(:two) }
    assert_equal "409", write_through_the_api(document, "<p>Written through the API.</p>").code

    using_session("colleague") do
      page.execute_script("Turbo.visit('#{tools_path}')")
      assert_current_path tools_path
    end

    assert_eventually { document.reload.locked_by.nil? }
  end

  test "opening a document and typing nothing leaves it as it was saved" do
    document = docs_documents(:shared_notes)
    document.update!(content: "<p>Notes nobody touches</p>")
    yesterday = 1.day.ago.change(usec: 0)
    document.update_columns(updated_by_id: users(:two).id, last_edited_at: yesterday)

    # The first to open it builds the shared copy, the next one joins it
    2.times do
      open_editor document
      assert_selector ".ProseMirror", text: "Notes nobody touches"
      # Longer than the autosave waits
      sleep 3
      assert_selector "[data-document-editor-target='saveIndicator']", text: "Saved"
      assert_equal [ users(:two), yesterday ], [ document.reload.updated_by, document.last_edited_at ]

      page.execute_script("Turbo.visit('#{tools_path}')")
      assert_current_path tools_path
      assert_equal [ users(:two), yesterday ], [ document.reload.updated_by, document.last_edited_at ]
    end
  end

  test "what someone else types is saved by them, not by everyone who has the document open" do
    document = docs_documents(:shared_notes)
    open_editor document

    using_session("colleague") do
      sign_in_as users(:two)
      assert_selector "aside.sidebar"
      open_editor document
      editor.send_keys(:end, "Two writes here.")
      assert_eventually { document.reload.content.to_plain_text.include?("Two writes here.") }
    end

    assert_selector ".ProseMirror", text: "Two writes here."
    sleep 3
    assert_equal users(:two), document.reload.updated_by
  end

  test "a page with the document open says so without anything being typed" do
    document = docs_documents(:shared_notes)
    open_editor document
    assert_eventually { document.reload.locked_by == users(:one) }

    stub_const(DocumentSyncChannel, :HOLD_EVERY, 0.seconds) do
      # As after five minutes without a word from the page
      document.update_columns(locked_by_id: nil, locked_at: nil)
      # What the page does every minute
      page.execute_script(<<~JS)
        const element = document.querySelector("[data-controller~='document-editor']")
        window.Stimulus.getControllerForElementAndIdentifier(element, "document-editor").sync.send("still_here")
      JS

      assert_eventually { document.reload.locked_by == users(:one) }
    end
  end

  test "filtering documents in the topbar finds matches by title and text and clears cleanly" do
    @document.update!(content: "<p>Quarterly budget review notes</p>")
    docs_documents(:project_plan).update!(content: "<p>Engineering milestones</p>")

    visit tool_docs_path(@tool)
    wait_for_turbo

    search = find("input[type='search'][name='q']")
    search.fill_in with: "budget"
    search.send_keys(:return)

    assert_selector "[data-document-id='#{@document.id}']"
    assert_no_selector "[data-document-id='#{docs_documents(:project_plan).id}']"
    assert_text "Results for “budget”"

    find("button[aria-label='More actions for #{@tool.name}']").click
    find(".context-menu [role=menuitem]", text: "Grid view").click
    assert_current_path(/view=grid/)
    assert_selector "[data-document-id='#{@document.id}']"
    assert_no_selector "[data-document-id='#{docs_documents(:project_plan).id}']"

    click_on "Clear"
    assert_selector "[data-document-id='#{@document.id}']"
    assert_selector "[data-document-id='#{docs_documents(:project_plan).id}']"
  end

  test "paginating through more than 30 documents" do
    32.times do |index|
      @tool.documents.create!(title: format("Note %02d", index), last_edited_at: index.minutes.ago)
    end

    visit tool_docs_path(@tool)
    wait_for_turbo

    assert_selector "[data-document-id]", count: 30
    assert_selector "nav[aria-label='Pages']", text: "1 / 2"

    find("a[title='Next page']").click
    assert_selector "nav[aria-label='Pages']", text: "2 / 2"
    assert_selector "[data-document-id]", count: @tool.documents.active.count - 30

    find("a[title='Previous page']").click
    assert_selector "nav[aria-label='Pages']", text: "1 / 2"
  end

  test "list view places the edited time below the title, narrow and wide" do
    @document.update!(title: "A long meeting title that should stay readable on a phone", content: "<p>Notes</p>")
    original_size = page.current_window.size

    begin
      page.current_window.resize_to(390, 844)
      visit tool_docs_path(@tool, view: "list")
      wait_for_turbo

      narrow = page.evaluate_script(<<~JS)
        (() => {
          const row = document.querySelector("[data-document-id='#{@document.id}']")
          const title = row.querySelector("h2").getBoundingClientRect()
          const time = row.querySelector("[data-document-edited-at]").getBoundingClientRect()
          return { titleBottom: title.bottom, timeTop: time.top }
        })()
      JS
      assert_operator narrow["timeTop"], :>=, narrow["titleBottom"] - 1

      page.current_window.resize_to(1280, 800)
      wide = page.evaluate_script(<<~JS)
        (() => {
          const row = document.querySelector("[data-document-id='#{@document.id}']")
          const title = row.querySelector("h2").getBoundingClientRect()
          const time = row.querySelector("[data-document-edited-at]").getBoundingClientRect()
          return { titleBottom: title.bottom, timeTop: time.top }
        })()
      JS
      assert_operator wide["timeTop"], :>=, wide["titleBottom"] - 1
    ensure
      page.current_window.resize_to(*original_size)
    end
  end

  test "heading menu switches between heading levels 1 to 3 and paragraph" do
    visit edit_tool_docs_document_path(@tool, docs_documents(:empty_document))
    wait_for_turbo
    wait_for_stimulus "document-editor"

    editor.send_keys("Section title")
    find("[data-document-editor-target='headingButton']").click
    find("[data-document-editor-target='headingMenu'] [data-heading-level='2']").click

    assert_selector ".ProseMirror h2", text: "Section title"
    assert_selector "[data-document-editor-target='headingLabel']", text: "H2"

    find("[data-document-editor-target='headingButton']").click
    find("[data-document-editor-target='headingMenu'] [data-heading-level='3']").click

    assert_selector ".ProseMirror h3", text: "Section title"
    assert_selector "[data-document-editor-target='headingLabel']", text: "H3"

    find("[data-document-editor-target='headingButton']").click
    find("[data-document-editor-target='headingMenu'] [data-heading-level='0']").click

    assert_selector ".ProseMirror p", text: "Section title"
    assert_selector "[data-document-editor-target='headingLabel']", text: "H"
  end

  test "editor actions menu copies link, copies markdown after saving, and prints" do
    @document.update!(title: "Sprint Notes", content: "<h2>Goals</h2><p>Ship fast</p>")
    visit edit_tool_docs_document_path(@tool, @document)
    wait_for_turbo
    wait_for_stimulus "document-editor"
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
    find("[data-document-actions-target='menu'] [role='menuitem']", text: "Copy link").click
    assert_eventually { page.evaluate_script("window.__copied")&.end_with?(tool_docs_document_path(@tool, @document)) }

    editor.send_keys(:end, " today")
    find("button[aria-label='More actions']").click
    find("[data-document-actions-target='menu'] [role='menuitem']", text: "Copy as Markdown").click
    assert_eventually { page.evaluate_script("window.__copied").to_s.include?("Ship fast today") }
    assert_includes page.evaluate_script("window.__copied"), "# Sprint Notes"

    find("button[aria-label='More actions']").click
    find("[data-document-actions-target='menu'] [role='menuitem']", text: "Print").click
    assert page.evaluate_script("window.__printed")
    assert page.evaluate_script("window.__markedDuringPrint")
    assert_selector "[data-document-printable][data-printing]"
    page.execute_script("window.dispatchEvent(new Event('afterprint'))")
    assert_no_selector "[data-document-printable][data-printing]"
  end

  test "editor table of contents reflects headings live" do
    @document.update!(content: "<h1>Overview</h1><p>Intro</p><h2>Details</h2><p>Body</p>")
    visit edit_tool_docs_document_path(@tool, @document)
    wait_for_turbo
    wait_for_stimulus "document-editor"
    wait_for_stimulus "document-toc"

    assert_selector "[data-document-toc-target='railList'] button", text: "Overview", visible: :all
    assert_selector "[data-document-toc-target='railList'] button", text: "Details", visible: :all
  end

  test "inserting and editing a table persists across reload" do
    document = docs_documents(:empty_document)
    visit edit_tool_docs_document_path(@tool, document)
    wait_for_turbo
    wait_for_stimulus "document-editor"

    assert_no_selector "[data-document-editor-target='tableMenuButton']:not([hidden])"
    find("[data-document-editor-target='insertTableButton']").click

    assert_selector ".ProseMirror table tr", count: 3
    assert_selector ".ProseMirror table th", count: 3
    assert_selector "[data-document-editor-target='tableMenuButton']:not([hidden])"

    editor.send_keys("Header One", :tab, "Header Two", :tab, "Header Three", :tab, "Cell A")

    find("[data-document-editor-target='tableMenuButton']").click
    find("[data-document-editor-target='tableMenu'] [data-table-action='addRowAfter']").click
    assert_selector ".ProseMirror table tr", count: 4

    assert_eventually { document.reload.content.to_plain_text.include?("Cell A") }

    visit edit_tool_docs_document_path(@tool, document)
    wait_for_turbo
    wait_for_stimulus "document-editor"

    assert_selector ".ProseMirror table tr", count: 4
    assert_selector ".ProseMirror table th", text: "Header One"
    assert_selector ".ProseMirror table td", text: "Cell A"

    visit tool_docs_document_path(@tool, document)
    wait_for_turbo
    assert_selector ".document-view table th", text: "Header One"
    assert_selector ".document-view table td", text: "Cell A"
  end

  test "inserting and toggling a task list persists across reload" do
    document = docs_documents(:empty_document)
    visit edit_tool_docs_document_path(@tool, document)
    wait_for_turbo
    wait_for_stimulus "document-editor"

    find("[data-document-editor-target='taskListButton']").click
    assert_selector "[data-document-editor-target='taskListButton'][data-active='true']"
    editor.send_keys("First task", :return, "Second task")

    assert_selector ".ProseMirror ul[data-type='taskList'] > li", count: 2
    first_item = find(".ProseMirror ul[data-type='taskList'] > li", text: "First task")
    first_item.find("input[type='checkbox']").click
    assert_selector ".ProseMirror ul[data-type='taskList'] > li[data-checked='true']", text: "First task"

    assert_eventually { document.reload.sanitized_content_html.include?('data-checked="true"') }

    visit edit_tool_docs_document_path(@tool, document)
    wait_for_turbo
    wait_for_stimulus "document-editor"

    assert_selector ".ProseMirror ul[data-type='taskList'] > li[data-checked='true']", text: "First task"
    assert_selector ".ProseMirror ul[data-type='taskList'] > li[data-checked='false']", text: "Second task"

    visit tool_docs_document_path(@tool, document)
    wait_for_turbo
    assert_selector ".document-view ul[data-type='taskList'] > li[data-checked='true']", text: "First task"
    assert_selector ".document-view ul[data-type='taskList'] > li[data-checked='false']", text: "Second task"
    assert_selector ".document-view ul[data-type='taskList'] input[type='checkbox'][disabled]", count: 2
  end

  private

  # The editor can't be typed in until the shared copy has arrived
  def editor
    find("[data-document-editor-target='editor']:not([inert]) .ProseMirror")
  end

  # Turbo.visit, not Capybara's: a fresh page load leaves the old socket to time
  # out, and starts a new JavaScript world without the line that was cut
  def open_editor(document)
    path = edit_tool_docs_document_path(document.tool, document)
    if page.current_path.blank?
      visit path
    else
      page.execute_script("Turbo.visit('#{path}')")
    end
    assert_current_path path
    wait_for_stimulus "document-editor"
  end

  # As users(:one), whose own editor doesn't stop the write. Returns the response.
  def write_through_the_api(document, content)
    token = users(:one).access_tokens.create!(name: "Test token", permission: "write").token
    uri = URI.join(page.server.base_url, tool_docs_document_path(document.tool, document))

    Net::HTTP.start(uri.host, uri.port) do |http|
      http.patch(uri.path, { docs_document: { content: content } }.to_json,
        "Authorization" => "Bearer #{token}", "Content-Type" => "application/json", "Accept" => "application/json")
    end
  end

  # The page's Action Cable connection, closed and kept from coming back by
  # itself: a laptop asleep, a network that went away. With a document, waits
  # until the server has noticed.
  def cut_the_line(document = nil)
    with_the_line("consumer.connection.open = () => false; consumer.connection.close({ allowReconnect: false }); consumer.connection.webSocket?.close()")
    assert_eventually { DocumentPresence.connections(document.id, users(:one).id).zero? } if document
  end

  def restore_the_line
    with_the_line("delete consumer.connection.open; consumer.connection.open()")
  end

  # Changes leave a few at a time (see document_sync.js): waits until none are
  # left waiting, whether or not there was a line for them to leave on
  def assert_changes_sent
    assert_eventually do
      page.evaluate_script(<<~JS)
        (() => {
          const element = document.querySelector("[data-controller~='document-editor']")
          return window.Stimulus.getControllerForElementAndIdentifier(element, "document-editor").sync.pending.length === 0
        })()
      JS
    end
  end

  def with_the_line(script)
    page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      import("channels/consumer").then(({ default: consumer }) => { #{script}; done() })
    JS
  end

  def assert_eventually(timeout: 5)
    deadline = Time.current + timeout
    sleep 0.1 until yield || Time.current > deadline
    assert yield, "condition wasn't met within #{timeout} seconds"
  end
end
