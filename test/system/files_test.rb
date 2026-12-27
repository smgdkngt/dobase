# frozen_string_literal: true

require "application_system_test_case"

class FilesTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @tool = tools(:my_files)
    sign_in_as(@user)
  end

  test "viewing files shows folders and files" do
    visit tool_files_path(@tool)

    assert_text "Documents"
    assert_text "Photos"
    assert_text "readme.txt"
  end

  test "the file or folder you are on shows beside the list, and Enter still opens its page" do
    file = @tool.file_items.create!(name: "list.csv", created_by: @user,
      file: { io: StringIO.new("Task,Owner\nShip it,Sem\n"), filename: "list.csv", content_type: "text/csv" })
    visit tool_files_path(@tool)

    find(".files-row", text: "list.csv").click
    within(".files-pane") do
      assert_selector "h2", text: "list.csv"
      assert_selector "td", text: "Ship it"
    end

    find(".files-row", text: "Documents").click
    within(".files-pane") do
      assert_selector "h2", text: "Documents"
      assert_selector ".files-pane-entry", text: "report.pdf"
    end

    find(".files-row", text: "list.csv").send_keys(:enter)
    assert_current_path tool_files_item_path(@tool, file)
  end

  test "a narrow window has the list without the pane" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit tool_files_path(@tool)

    find(".files-row", text: "readme.txt")
    assert_no_selector ".files-pane"
  end

  test "switching between grid and list view" do
    visit tool_files_path(@tool)

    assert_text "Documents"
    assert_text "readme.txt"

    find("button[aria-label='More actions for #{@tool.name}']").click
    find(".context-menu [role=menuitem]", text: "Grid view").click
    assert_current_path(/view=grid/)

    assert_text "Documents"
    assert_text "readme.txt"

    find("button[aria-label='More actions for #{@tool.name}']").click
    find(".context-menu [role=menuitem]", text: "List view").click
    assert_current_path(/view=list/)

    assert_text "Documents"
    assert_text "readme.txt"
  end

  test "on a phone a long name without spaces stays inside its tile, in two lines at most" do
    page.driver.browser.manage.window.resize_to(390, 844)
    file_items(:readme).update!(name: "com.tappytaps.android.babymonitor3g.trial_6.5.5-192_minAPI21(arm64-v8a,armeabi-v7a,x86,x86_64).apk")
    file_folders(:documents).update!(name: "Globalwire-20261012T112734Z-export-of-everything")

    visit tool_files_path(@tool, view: "grid")
    assert_selector "[data-item-name]", text: "com.tappytaps"

    tiles = page.evaluate_script(<<~JS)
      [...document.querySelectorAll("[data-item-type]")].map(tile => {
        const name = tile.querySelector("[data-item-name]")
        const box = tile.getBoundingClientRect(), text = name.getBoundingClientRect()
        const lines = Math.round(text.height / parseFloat(getComputedStyle(name).lineHeight))
        return { name: name.textContent.trim(), inside: text.left >= box.left - 0.5 && text.right <= box.right + 0.5,
                 fits: name.scrollWidth <= name.clientWidth, lines }
      })
    JS

    assert tiles.any?
    tiles.each do |tile|
      assert tile["inside"], "#{tile["name"]} reaches outside its tile"
      assert tile["fits"], "#{tile["name"]} is wider than its tile"
      assert_operator tile["lines"], :<=, 2, "#{tile["name"]} takes more than two lines"
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "creating a new folder via dialog" do
    visit tool_files_path(@tool)

    find("button[aria-label='More actions for #{@tool.name}']").click
    find(".context-menu [role=menuitem]", text: "New folder").click

    # Fill in and submit using JS to avoid native dialog interaction issues
    page.execute_script(<<~JS)
      const input = document.querySelector("[id^='folder_name']");
      const nativeInputValueSetter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value').set;
      nativeInputValueSetter.call(input, 'Projects');
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.form.requestSubmit();
    JS

    assert_text "Projects"
    assert ::Files::Folder.exists?(name: "Projects")
  end

  test "navigating into folder shows breadcrumbs and contents" do
    visit tool_files_path(@tool)

    wait_for_turbo
    folder = find("[data-item-type='folder'][data-item-id='#{file_folders(:documents).id}']")
    folder.double_click
    # Double-click triggers Turbo.visit via Stimulus — wait for navigation
    assert_selector "nav", text: "Documents", wait: 10
    assert_text "Subfolder"
    assert_text "report.pdf"
  end

  test "creating a share link for a file" do
    visit tool_files_path(@tool, folder_id: file_folders(:documents).id)

    file = file_items(:report)
    assert_text "report.pdf"

    open_context_menu(file)
    click_on "Share"

    within "dialog[open]" do
      assert_selector "button", text: "Create Link"
      click_on "Create Link"
      assert_selector "button", text: "Copy", wait: 5
    end

    assert file.reload.share.present?, "Expected share to be created for file"
  end

  test "removing a share link" do
    visit tool_files_path(@tool)

    file = file_items(:readme)
    assert file.share.present?, "Fixture should have an existing share"
    assert_text "readme.txt"

    open_context_menu(file)
    click_on "Share"

    within "dialog[open]" do
      click_on "Remove Share"
    end

    # Custom turbo confirm dialog
    within "dialog#turbo-confirm-dialog" do
      find("button[value='confirm']").click
    end

    # The request may still be on its way after the click
    assert_db_change -> { file.reload.share.nil? }
  end

  test "the file page's Share button updates to Shared after creating a link" do
    file = file_items(:report)
    file.file.attach(io: StringIO.new("quarterly numbers"), filename: "report.pdf", content_type: "application/pdf")
    visit tool_files_item_path(@tool, file)
    wait_for_turbo
    wait_for_stimulus "file-preview"

    click_on "Share"
    within("dialog[open]") do
      click_on "Create Link"
      assert_selector "input[readonly]", wait: 5
      assert_selector "button", text: "Copy"
    end

    assert_selector "button", text: "Shared", wait: 5
    assert_no_selector "button", text: /\AShare\z/
    selected = page.evaluate_script(<<~JS)
      (() => {
        const input = document.querySelector("dialog[open] input[readonly]")
        return Boolean(input && input.selectionStart === 0 && input.selectionEnd === input.value.length && input.value.length > 0)
      })()
    JS
    assert selected, "Expected share link input to stay open and selected after Create Link"

    find("dialog[open]").send_keys(:escape)
    assert_no_selector "dialog[open]"
    find("button[aria-label='Details']").click
    assert_text "Public link active"
  end

  test "an expired share is shown as expired, not active" do
    file = file_items(:report)
    file.file.attach(io: StringIO.new("quarterly numbers"), filename: "report.pdf", content_type: "application/pdf")
    file.create_share!(created_by: @user, expires_at: 1.day.ago)
    visit tool_files_item_path(@tool, file)
    wait_for_turbo

    find("button[aria-label='Details']").click
    assert_text "Public link expired"
    assert_no_text "Public link active"

    click_on "Shared"
    within "dialog[open]" do
      assert_text "Expired on"
      assert_no_selector "input[readonly]"
    end
  end

  test "removing a folder share closes the dialog instead of leaving it blank" do
    photos = file_folders(:photos)
    photos.create_share!(created_by: @user)
    visit tool_files_path(@tool)
    wait_for_turbo

    open_context_menu(photos)
    click_on "Share"
    within("dialog[open]") { click_on "Remove Share" }
    within("dialog#turbo-confirm-dialog") { find("button[value='confirm']").click }

    assert_db_change(-> { photos.reload.share.nil? })
    assert_no_selector "[data-files-target='shareDialog'][open]", wait: 5
  end

  test "downloading a selection of a folder and a file as one zip" do
    file_items(:readme).file.attach(io: StringIO.new("read me first"), filename: "readme.txt", content_type: "text/plain")
    file_items(:report).file.attach(io: StringIO.new("quarterly numbers"), filename: "report.pdf", content_type: "application/pdf")

    visit tool_files_path(@tool)
    wait_for_turbo

    Dir.mktmpdir do |downloads|
      page.driver.browser.download_path = downloads

      select_items file_folders(:documents), file_items(:readme)
      assert_text "2 selected"

      click_on "Download"

      zip = wait_for_download(File.join(downloads, "My Files.zip"))
      entries = Zip::File.open(zip) { |archive| archive.entries.to_h { |entry| [ entry.name, entry.get_input_stream.read ] } }
      assert_equal({ "Documents/report.pdf" => "quarterly numbers", "readme.txt" => "read me first" }, entries)
    end
  end

  test "deleting the selection from the toolbar after confirming" do
    documents, readme, report = file_folders(:documents), file_items(:readme), file_items(:report)
    visit tool_files_path(@tool)
    wait_for_turbo

    select_items documents, readme
    click_on "Delete"
    within "dialog#turbo-confirm-dialog" do
      assert_text "Delete 2 items and everything in them?"
      click_on "Cancel"
    end

    assert_selector item_selector(readme)
    assert_text "2 selected"

    click_on "Delete"
    within("dialog#turbo-confirm-dialog") { click_on "Delete" }

    assert_no_selector item_selector(readme)
    assert_no_selector item_selector(documents)
    assert_no_text "2 selected"
    assert documents.reload.trashed?
    assert report.reload.trashed?

    # The deleted items don't linger in the selection
    find(item_selector(file_folders(:photos))).click(:meta)
    assert_text "1 selected"
  end

  test "the context menu deletes just the item when it isn't selected" do
    documents, readme = file_folders(:documents), file_items(:readme)
    visit tool_files_path(@tool)
    wait_for_turbo

    select_items documents
    find(item_selector(readme)).right_click
    assert_text "1 selected"
    within(".context-menu") { click_on "Delete" }

    within "dialog#turbo-confirm-dialog" do
      assert_text "Delete readme.txt?"
      click_on "Delete"
    end

    assert_no_selector item_selector(readme)
    assert_selector item_selector(documents)
    assert ::Files::Folder.exists?(documents.id)
  end

  test "cancelling context-menu delete clears the pending delete target" do
    documents, readme, report = file_folders(:documents), file_items(:readme), file_items(:report)
    readme.file.attach(io: StringIO.new("read me first"), filename: "readme.txt", content_type: "text/plain")
    report.file.attach(io: StringIO.new("quarterly numbers"), filename: "report.pdf", content_type: "application/pdf")

    visit tool_files_path(@tool)
    wait_for_turbo

    Dir.mktmpdir do |downloads|
      page.driver.browser.download_path = downloads

      select_items documents
      find(item_selector(readme)).right_click
      within(".context-menu") { click_on "Delete" }

      within "dialog#turbo-confirm-dialog" do
        assert_text "Delete readme.txt?"
        click_on "Cancel"
      end

      assert_selector item_selector(readme)
      click_on "Download"

      file = wait_for_download(File.join(downloads, "readme.txt"))
      assert_equal "read me first", File.read(file)
    end
  end

  test "the context menu deletes the whole selection when the item is part of it" do
    documents, readme = file_folders(:documents), file_items(:readme)
    visit tool_files_path(@tool)
    wait_for_turbo

    select_items documents, readme
    find(item_selector(readme)).right_click
    assert_text "2 selected"
    within(".context-menu") { click_on "Delete" }

    within "dialog#turbo-confirm-dialog" do
      assert_text "Delete 2 items and everything in them?"
      click_on "Delete"
    end

    assert_no_selector item_selector(readme)
    assert_no_selector item_selector(documents)
  end

  test "Escape clears the selection" do
    readme = file_items(:readme)
    visit tool_files_path(@tool)
    wait_for_turbo

    select_items readme
    assert_text "1 selected"

    page.send_keys :escape

    assert_no_text "1 selected"
    assert_no_selector "#{item_selector(readme)}.ring-accent"
  end

  test "the same file can be uploaded twice in a row" do
    # With a picture there already, the toolbar looks the same after the upload and the
    # refresh keeps its elements
    @tool.file_items.create!(name: "one.png", file: {
      io: File.open(Rails.root.join("test/fixtures/files/sample.png")), filename: "one.png", content_type: "image/png"
    })
    visit tool_files_path(@tool)
    wait_for_turbo
    wait_for_stimulus "file-upload"
    picture = Rails.root.join("test/fixtures/files/sample.png")

    find("[data-file-upload-target='input']", visible: :all).attach_file(picture, make_visible: true)
    assert_db_change(-> { @tool.file_items.where(name: "sample.png").count == 1 })
    assert_selector "[aria-label='View sample.png']", visible: :all, count: 1
    wait_for_turbo
    # A browser only says a file was picked when the input changes, and the refresh after
    # an upload keeps the input. (Selenium reports a change either way.)
    assert_equal 0, evaluate_script("document.querySelector(\"[data-file-upload-target='input']\").files.length"),
      "the input still holds the uploaded file, so picking it again would do nothing"

    find("[data-file-upload-target='input']", visible: :all).attach_file(picture, make_visible: true)
    assert_selector "dialog[data-file-upload-target='conflictDialog'][open]"
    within "dialog[data-file-upload-target='conflictDialog']" do
      assert_text "sample.png already exists in this folder"
      click_button "Keep both"
    end
    assert_db_change(-> { @tool.file_items.where(name: "sample (2).png").count == 1 })
    assert_selector "[aria-label='View sample (2).png']", visible: :all, count: 1
  end

  test "dragging a folder into its own subfolder says why it can't go there" do
    documents = file_folders(:documents)
    subfolder = file_folders(:nested_folder)

    visit tool_files_path(@tool, folder_id: documents.id)
    wait_for_turbo

    drop_on subfolder, folders: [ documents ]

    assert_text "A folder can't be moved into itself or one of its subfolders", wait: 5
    assert_nil documents.reload.parent_id
  end

  test "moving a file and a folder selection via the Move to dialog" do
    readme = file_items(:readme)
    documents = file_folders(:documents)
    subfolder = file_folders(:nested_folder)
    photos = file_folders(:photos)

    visit tool_files_path(@tool)
    wait_for_turbo

    open_context_menu(readme)
    within(".context-menu") { click_on "Move to…" }

    within "dialog[data-files-target='moveDialog'][open]" do
      find("label[data-folder-id='#{subfolder.id}']").click
      click_on "Move"
    end

    assert_db_change(-> { readme.reload.folder_id == subfolder.id })
    assert_no_selector item_selector(readme)

    select_items documents
    find("[data-file-selection-target='bulkToolbar'] button[title='Move to…']").click

    within "dialog[data-files-target='moveDialog'][open]" do
      assert_selector "label[data-folder-id='#{documents.id}'] input[disabled]", visible: :all
      assert_selector "label[data-folder-id='#{subfolder.id}'] input[disabled]", visible: :all
      find("label[data-folder-id='#{photos.id}']").click
      click_on "Move"
    end

    assert_db_change(-> { documents.reload.parent_id == photos.id })
  end

  test "copying a link from the Files context menu" do
    readme = file_items(:readme)
    visit tool_files_path(@tool)
    wait_for_turbo

    page.execute_script(<<~JS)
      window.__copied = null
      Object.defineProperty(navigator, "clipboard", { value: { writeText: (text) => { window.__copied = text; return Promise.resolve() } }, configurable: true })
    JS

    find(item_selector(readme)).right_click
    find(".context-menu [role=menuitem]", text: "Copy link").click

    assert_text "Copied"
    assert_equal "#{page.evaluate_script("location.origin")}#{tool_files_item_path(@tool, readme)}", page.evaluate_script("window.__copied")
  end

  test "editing expiry and password on an existing share link" do
    file = file_items(:readme)
    visit tool_files_path(@tool)
    wait_for_turbo

    open_context_menu(file)
    within(".context-menu") { click_on "Share" }

    within "dialog[open]" do
      fill_in "Expiration (optional)", with: Date.new(2031, 5, 15)
      fill_in "Password (optional)", with: "new-secret"
      click_on "Save"

      assert_text "Saved", wait: 5
      assert_text "Password protected"
      assert_text "Expires May 15, 2031"

      check "Remove password"
      click_on "Save"

      assert_no_text "Password protected", wait: 5
    end

    assert_not file.reload.share.password_protected?
  end

  test "a public shared folder lists its files by name, opens a picture large and downloads from its row" do
    documents = file_folders(:documents)
    documents.files.update_all(trashed_at: Time.current)
    documents.children.update_all(trashed_at: Time.current)
    picture = Rails.root.join("test/fixtures/files/sample.png")
    [ "10 bloemen.png", "02 kerk.png" ].each do |name|
      @tool.file_items.create!(name: name, folder: documents, file: { io: File.open(picture), filename: name, content_type: "image/png" })
    end
    long_name = "draaiboek uitvaart woensdag met alle tijden en namen erin.pdf"
    @tool.file_items.create!(name: long_name, folder: documents,
      file: { io: StringIO.new("%PDF-1.4"), filename: long_name, content_type: "application/pdf" })
    share = documents.create_share!(created_by: @user)

    using_session("a stranger") do
      page.driver.browser.manage.window.resize_to(390, 844)
      visit share_path(share.token)
      wait_for_stimulus "gallery"

      assert_equal [ "02 kerk.png", "10 bloemen.png", long_name ], all("ul li .wrap-anywhere").map(&:text)
      name = find("ul li .wrap-anywhere", text: long_name)
      assert_equal name.native.property("scrollWidth"), name.native.property("clientWidth"), "the whole name shows"
      assert_selector "a[download='#{long_name}'][aria-label='Download #{long_name}']"

      click_on "02 kerk.png"
      assert_selector "[data-gallery-target='overlay']", text: "02 kerk.png"
    end
  end

  test "a pdf in a public shared folder says its name and how to open it first, and on a phone leaves the frame out" do
    documents = file_folders(:documents)
    pdf = @tool.file_items.create!(name: "draaiboek.pdf", folder: documents,
      file: { io: StringIO.new("%PDF-1.4"), filename: "draaiboek.pdf", content_type: "application/pdf" })
    share = documents.create_share!(created_by: @user)

    using_session("a stranger") do
      page.driver.browser.manage.window.resize_to(390, 844)
      visit share_file_path(share.token, pdf)

      assert_selector "h1", text: "draaiboek.pdf"
      assert_selector "a[target='_blank']", text: "Open"
      assert_selector "a[download='draaiboek.pdf']", text: "Download"
      assert_operator find("a", text: "Download").rect.y, :<, 300
      assert_no_selector "iframe[type='application/pdf']"

      page.driver.browser.manage.window.resize_to(1100, 800)
      assert_selector "iframe[type='application/pdf']"
    end
  end

  test "navigating subfolders and opening files on a public shared folder link" do
    documents = file_folders(:documents)
    subfolder = file_folders(:nested_folder)
    report = file_items(:report)
    report.update!(folder: subfolder)
    report.file.attach(io: StringIO.new("%PDF-1.4"), filename: "report.pdf", content_type: "application/pdf")
    share = documents.create_share!(created_by: @user)

    using_session("a stranger") do
      visit share_path(share.token)
      assert_text "1 folder"
      assert_no_text "0 files"

      click_on "Subfolder"
      assert_selector "nav[aria-label='Breadcrumb']", text: "Documents"
      assert_text "report.pdf"

      click_on "report.pdf"
      assert_text "report.pdf"

      click_on "Back to folder"
      assert_selector "nav[aria-label='Breadcrumb']", text: "Subfolder"
    end
  end

  test "on a touch pointer a single tap opens an item and a long press selects it" do
    documents = file_folders(:documents)
    readme = file_items(:readme)

    visit tool_files_path(@tool)
    wait_for_turbo
    wait_for_stimulus "file-selection"

    page.execute_script(<<~JS, find(item_selector(readme)))
      const el = arguments[0]
      el.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true, button: 0, clientX: 10, clientY: 10, pointerType: "touch" }))
    JS
    assert_text "1 selected", wait: 3

    page.execute_script(<<~JS, find(item_selector(readme)))
      arguments[0].dispatchEvent(new PointerEvent("pointerup", { bubbles: true, button: 0, clientX: 10, clientY: 10, pointerType: "touch" }))
    JS
    find("[data-file-selection-target='bulkToolbar'] button[title='Deselect all']").click
    assert_no_text "1 selected"

    # Mouse click selects instead of opening
    find(item_selector(readme)).click
    assert_text "1 selected"
    find("[data-file-selection-target='bulkToolbar'] button[title='Deselect all']").click
    assert_no_text "1 selected"

    # Touch tap opens the folder
    page.execute_script(<<~JS, find(item_selector(documents)))
      const el = arguments[0]
      el.dispatchEvent(new PointerEvent("pointerdown", { bubbles: true, button: 0, clientX: 10, clientY: 10, pointerType: "touch" }))
      el.dispatchEvent(new PointerEvent("pointerup", { bubbles: true, button: 0, clientX: 10, clientY: 10, pointerType: "touch" }))
      el.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }))
    JS
    assert_selector "nav", text: "Documents", wait: 10
  end

  test "a shared csv on a phone keeps words intact instead of breaking per letter" do
    page.driver.browser.manage.window.resize_to(390, 844)
    csv = "Customer,Status,Invoice,Amount,Department,Notes\nAcme,Approved,INV-2026,1250,Engineering,Quarterly\n"
    item = @tool.file_items.create!(name: "invoices.csv", file: { io: StringIO.new(csv), filename: "invoices.csv", content_type: "text/csv" })
    share = item.create_share!(created_by: @user)

    using_session("a stranger") do
      visit share_path(share.token)
      assert_selector "table.cell-table td", text: "Customer"

      line_counts = page.evaluate_script(<<~JS)
        [...document.querySelectorAll("table.cell-table td")].map(td => {
          const style = getComputedStyle(td)
          const lh = parseFloat(style.lineHeight)
          const height = td.getBoundingClientRect().height - parseFloat(style.paddingTop) - parseFloat(style.paddingBottom)
          return { text: td.textContent.trim(), lines: Math.round(height / lh) }
        })
      JS

      line_counts.each do |cell|
        assert_operator cell["lines"], :<=, 2, "Expected #{cell['text']} not to break letter-by-letter"
      end
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "searching files in the topbar finds text inside files and shows folder path and excerpt" do
    acme = @tool.file_folders.create!(name: "Acme")
    item = @tool.file_items.create!(name: "overleg.md", folder: acme,
      file: { io: StringIO.new("Client asked about the meerkat rollout timeline."), filename: "overleg.md", content_type: "text/markdown" })
    Files::SearchIndex.write(item)

    visit tool_files_path(@tool)
    wait_for_turbo

    find("input[name='q']").fill_in(with: "meerkat\n")

    assert_text "Results for “meerkat”"
    assert_text "overleg.md"
    assert_text "Acme"
    assert_text "rollout timeline"

    click_link "Clear"
    assert_no_text "Results for “meerkat”"
  end

  test "list view column headers sort by name, size, and date" do
    @tool.file_items.create!(name: "alpha.txt", file_size: 10, created_at: 3.days.ago)
    @tool.file_items.create!(name: "zeta.txt", file_size: 50_000, created_at: 1.day.ago)

    visit tool_files_path(@tool, view: "list")
    wait_for_turbo

    within ".files-list-header" do
      click_link "Size"
    end
    wait_for_turbo

    names = all("[data-item-type='file'] [data-item-name]").map { |el| el.text.strip }
    assert_operator names.index("zeta.txt"), :<, names.index("alpha.txt")
  end

  test "file reading page puts Details in a popover, navigates siblings, and builds a TOC" do
    first = @tool.file_items.create!(name: "01-alpha.md",
      file: { io: StringIO.new("# Intro\n\nFirst\n\n## Agenda\n\nItems"), filename: "01-alpha.md", content_type: "text/markdown" })
    second = @tool.file_items.create!(name: "02-beta.md",
      file: { io: StringIO.new("# Second\n\nBody"), filename: "02-beta.md", content_type: "text/markdown" })

    visit tool_files_item_path(@tool, first)
    wait_for_turbo

    assert_no_selector "#file-details-#{@tool.id}-#{first.id}:popover-open"
    find("button[aria-label='Details']").click
    assert_selector "#file-details-#{@tool.id}-#{first.id}:popover-open"
    assert_text "Size"

    assert_selector "[data-document-toc-target='railList'] button", text: "Agenda"

    find("a[href='#{tool_files_item_path(@tool, second)}']").click
    wait_for_turbo
    assert_selector "h1", text: "02-beta.md"
  end

  private

  # A drag that ends on a folder, without the pointer gymnastics: the browser
  # hands the controller the dragged items as JSON, so the test does the same.
  def drop_on(folder, files: [], folders: [])
    payload = { files: files.map { |file| file.id.to_s }, folders: folders.map { |dragged| dragged.id.to_s } }.to_json

    page.execute_script(<<~JS, find(item_selector(folder)), payload)
      const transfer = new DataTransfer()
      transfer.setData("application/json", arguments[1])
      arguments[0].dispatchEvent(new DragEvent("drop", { dataTransfer: transfer, bubbles: true, cancelable: true }))
    JS
  end

  # Chrome saves to a .crdownload file and renames it once the download is done.
  def wait_for_download(path, timeout: 10)
    deadline = Time.now + timeout
    # Chrome holds the name with an empty file while the download is still on its way
    sleep 0.2 until File.size?(path) || Time.now > deadline
    assert File.size?(path), "Expected #{File.basename(path)} to be downloaded"
    path
  end

  def item_selector(record)
    type = record.is_a?(::Files::Folder) ? "folder" : "file"
    "[data-item-type='#{type}'][data-item-id='#{record.id}']"
  end

  # Clicks the first item and Cmd-clicks the others onto the selection.
  def select_items(first, *others)
    find(item_selector(first)).click
    others.each { |record| find(item_selector(record)).click(:meta) }
  end

  def open_context_menu(record)
    wait_for_stimulus "file-selection"
    item = find(item_selector(record))
    # Make the menu button visible (hover CSS unreliable in headless Chrome)
    menu_btn = item.find("button[data-action*='context-menu#show']", visible: :all)
    page.execute_script("arguments[0].style.opacity = '1'; arguments[0].style.pointerEvents = 'auto'", menu_btn.native)
    menu_btn.click
    find(".context-menu", visible: true, wait: 10)
  end
end
