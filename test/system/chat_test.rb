# frozen_string_literal: true

require "application_system_test_case"

class ChatTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    chat_type = ToolType.find_or_create_by!(slug: "chat") { |t| t.name = "Chat"; t.icon = "message-circle"; t.enabled = true }
    @tool = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: @user)
    sign_in_as(@user)
  end

  test "a message broadcast from someone in another time zone shows the time in the viewer's zone" do
    @user.update!(timezone: "Tokyo")
    sent_at = 1.hour.ago.change(sec: 0)
    message = Time.use_zone("UTC") { @tool.chat.messages.create!(user: @user, body: "From London", created_at: sent_at) }

    visit tool_chat_path(@tool)
    wait_for_stimulus "local-time"
    # What the sender's request renders and broadcasts: the time in the sender's zone
    rendered = Time.use_zone("UTC") { ApplicationController.render(partial: "tools/chats/message", locals: { message: message }) }
    page.execute_script(<<~JS, rendered)
      const template = document.createElement("template")
      template.innerHTML = arguments[0].replace('id="', 'id="broadcast_')
      document.querySelector(".chat-messages").append(template.content)
    JS

    within("[id^='broadcast_']") { assert_selector "time", text: sent_at.in_time_zone("Tokyo").strftime("%-I:%M %p") }
  end

  test "a picked file shows its size the way the rest of the app does" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    path = File.join(Dir.mktmpdir, "notes.txt").tap { |file| File.write(file, "a" * 2048) }
    find("[data-chat-target='fileInput']", visible: :all).attach_file(path, make_visible: true)

    assert_selector "[data-filesize]", text: "2 KB"
  end

  test "a picked picture shows as a preview before it is sent" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    find("[data-chat-target='fileInput']", visible: :all)
      .attach_file(Rails.root.join("test/fixtures/files/sample.png"), make_visible: true)

    # The preview is a blob: address, which the content security policy has to allow
    assert_selector("[data-chat-target='filePreview'] img[alt='sample.png']") do |image|
      image.evaluate_script("this.complete && this.naturalWidth > 0")
    end
  end

  test "Enter pressed twice on a slow connection sends the message once" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    wait_for_stimulus "rich-text-input"

    editable = find("form rhino-editor .ProseMirror")
    editable.click
    editable.send_keys("Are you there?")
    page.driver.browser.network_conditions = { offline: false, latency: 700, throughput: 1_000_000 }
    editable.send_keys(:enter)
    editable.send_keys(:enter)

    assert_selector ".chat-messages", text: "Are you there?"
    wait_for_turbo
    sleep 1
    assert_equal 1, @tool.chat.messages.count
  ensure
    page.driver.browser.delete_network_conditions
  end

  test "on a slow connection a message leaves the box at once and shows as being sent until it is in" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    wait_for_stimulus "rich-text-input"

    editable = find("form rhino-editor .ProseMirror")
    editable.click
    editable.send_keys("On its way")
    page.driver.browser.network_conditions = { offline: false, latency: 1500, throughput: 1_000_000 }
    editable.send_keys(:enter)

    # Before the server has answered: the box is empty, the message is where it goes
    assert_no_selector "form rhino-editor .ProseMirror", text: "On its way", wait: 1
    assert_selector ".chat-messages", text: "On its way", wait: 1

    # Once it is in, the message itself stands there, once
    assert_selector ".chat-messages [data-message-id]", text: "On its way", wait: 10
    assert_no_selector "[data-chat-sending]", wait: 10
    assert_equal 1, @tool.chat.messages.where(user: @user).count { |message| message.body.to_plain_text == "On its way" }
  ensure
    page.driver.browser.delete_network_conditions
  end

  test "Enter on the list of people to mention picks one and sends nothing" do
    colleague = users(:two)
    @tool.collaborators.create!(user: colleague, role: "collaborator")
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    wait_for_stimulus "rich-text-input"

    editable = find("form rhino-editor .ProseMirror")
    editable.click
    editable.send_keys("hey @#{colleague.name.first(3)}")
    assert_selector ".mention-suggestion-item", text: colleague.name
    editable.send_keys(:enter)

    assert_selector "form rhino-editor .ProseMirror .mention", text: "@#{colleague.name}"
    assert_no_selector ".mention-suggestion"
    sleep 1
    assert_selector "form rhino-editor .ProseMirror", text: "hey @#{colleague.name}"
    assert_no_selector ".chat-messages [data-message-id]"
    assert_equal 0, @tool.chat.messages.count

    # The next Enter is the message's
    editable.send_keys("are you there?", :enter)
    assert_selector ".chat-messages [data-message-id]", text: "hey @#{colleague.name} are you there?"
    assert_equal 1, @tool.chat.messages.count
  end

  test "an empty message can't be sent" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    assert_no_difference -> { Chats::Message.count } do
      find("button[type=submit][title='Send message'], form.chat-form button[type=submit]", match: :first).click
      sleep 0.5
    end
  end

  test "the / shortcut focuses the message editor" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    assert_selector "rhino-editor"

    find("body").send_keys("/")
    sleep 0.3

    focused_in_editor = page.evaluate_script(<<~JS)
      !!document.activeElement.closest(".ProseMirror")
    JS
    assert focused_in_editor, "expected the editor to be focused after '/'"
  end

  test "disconnecting the chat controller removes its window focus listener" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    page.execute_script(<<~JS)
      window.__reads = 0
      const original = window.fetch
      window.fetch = (...args) => { if (String(args[0]).includes('/read')) window.__reads++; return original(...args) }
    JS

    # A bare arrow function passed straight to addEventListener (the bug)
    # can never be removed — disconnect()'s removeEventListener call is a
    # no-op for it, so the listener silently keeps firing after disconnect.
    page.execute_script(<<~JS)
      const el = document.querySelector("[data-controller~='chat']")
      const controller = window.Stimulus.getControllerForElementAndIdentifier(el, "chat")
      controller.disconnect()
    JS
    page.execute_script("window.dispatchEvent(new Event('focus'))")
    sleep 0.5

    assert_equal 0, page.evaluate_script("window.__reads"),
      "a focus event after disconnect() must not still trigger markAsRead"
  end

  test "the error slot survives being cleared, so a later failed send still shows its error" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    submit_blank_body
    assert_selector "[id$='_form_errors']", text: "can't be blank", wait: 5

    fill_in_editor("Hello there")
    click_send
    assert_no_text "can't be blank"
    assert_text "Hello there"

    submit_blank_body
    assert_selector "[id$='_form_errors']", text: "can't be blank", wait: 5
  end

  test "an owner is offered someone else's message to delete" do
    other = users(:two)
    @tool.collaborators.create!(user: other, role: "collaborator")
    @tool.chat.messages.create!(user: other, body: "Not mine")

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    assert_selector "[data-message-delete]:not(.hidden)", visible: :all, wait: 5
  end

  test "a collaborator is not offered someone else's message to delete" do
    other = users(:two)
    theirs = Tool.create!(name: "Their Chat", tool_type: @tool.tool_type, owner: other)
    theirs.collaborators.create!(user: @user, role: "collaborator")
    theirs.chat.messages.create!(user: other, body: "Not mine")

    visit tool_chat_path(theirs)
    wait_for_turbo
    wait_for_stimulus "chat"

    assert_text "Not mine"
    assert_selector "[data-message-delete].hidden", visible: :all
  end

  test "reaching the top of the chat loads older messages and keeps the reader's place" do
    (Chats::Chat::MESSAGES_PER_PAGE + 5).times do |index|
      @tool.chat.messages.create!(user: @user, body: "<p>Message #{index}</p>")
    end

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    assert_text "Message #{Chats::Chat::MESSAGES_PER_PAGE + 4}"
    assert_no_text "Message 0"

    page.execute_script("document.querySelector(\"[data-chat-target='messages']\").scrollTop = 0")

    assert_text "Message 0", wait: 5
    scroll_top = page.evaluate_script("document.querySelector(\"[data-chat-target='messages']\").scrollTop")
    assert scroll_top > 0,
      "expected the older messages to go in above the reader, not to drop them at the top of the chat"
  end

  test "what arrives leaves a reader who scrolled up where they are, and their own message brings them back" do
    colleague = users(:two)
    @tool.collaborators.create!(user: colleague, role: "collaborator")
    messages = 30.times.map do |index|
      @tool.chat.messages.create!(user: colleague, body: "<p>Message #{index}</p><p>with</p><p>more lines</p>")
    end

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    assert_text "Message 29"
    assert_operator chat_scroll_top, :>, 200, "the chat should be long enough to scroll"

    # At the newest message, the reader follows what arrives
    @tool.chat.messages.create!(user: colleague, body: "<p>Lunch?</p>")
    assert_text "Lunch?"
    assert_at_newest_message

    scroll_chat_to 100
    messages.last.reactions.create!(user: colleague, emoji: "🎉")
    assert_selector ".chat-reaction", text: "🎉"
    messages.last.update!(body: "<p>Rewritten</p>")
    assert_text "Rewritten"
    messages.first.destroy!
    assert_no_text "Message 0"
    ChatChannel.typing(@tool.chat, colleague)
    assert_text "#{colleague.name} is typing..."
    @tool.chat.messages.create!(user: colleague, body: "<p>Pizza</p>")
    assert_text "Pizza"
    # Scrolling to the newest message happened a moment after each of those
    sleep 0.3
    assert_operator chat_distance_from_newest, :>, 200, "the reader was taken to the newest message"

    fill_in_editor "Fine by me"
    click_send
    assert_text "Fine by me"
    assert_at_newest_message
  end

  test "coming to the chat from another tool lands on the newest message, with nothing of it behind the message box" do
    colleague = users(:two)
    30.times { |index| @tool.chat.messages.create!(user: colleague, body: "<p>Message #{index}</p>") }

    # From another page of the app the chat is drawn before its message box has its
    # height, which a first page load never shows
    visit edit_profile_path
    find(".sidebar a[href='#{tool_path(@tool)}']").click
    wait_for_stimulus "chat"
    assert_selector "rhino-editor .ProseMirror"

    assert_at_newest_message
    assert_operator chat_distance_from_newest, :<, 2
  end

  test "a picture that gets its height after the chat is drawn doesn't push the newest message out of sight" do
    30.times { |index| @tool.chat.messages.create!(user: @user, body: "<p>Message #{index}</p>") }
    visit tool_chat_path(@tool)
    wait_for_stimulus "chat"
    assert_at_newest_message

    page.execute_script(<<~JS)
      const late = document.createElement("div")
      late.style.height = "300px"
      document.querySelector(".chat-messages").append(late)
    JS
    # The chat follows on the browser's next frame, not within the script that added the picture
    assert_at_newest_message
    assert_operator chat_distance_from_newest, :<, 2

    # Someone who scrolled up to read is left where they are
    scroll_chat_to(0)
    page.execute_script("document.querySelector('.chat-messages').lastElementChild.style.height = '600px'")
    sleep 0.2
    assert_equal 0, chat_scroll_top
  end

  test "an author rewrites their own message from the page, and it says it was edited" do
    @tool.chat.messages.create!(user: @user, body: "<p>Tpyo</p>")

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    assert_text "Tpyo"

    # The actions come up under the pointer, and only for the author once the
    # message's own controller has connected.
    wait_for_stimulus "message"
    find("[data-message-id]", match: :first).hover
    find("[data-message-edit] a", visible: :all).execute_script("this.click()")
    assert_selector "turbo-frame[id^='body_chats_message'] rhino-editor", wait: 5

    within("turbo-frame[id^='body_chats_message']") do
      fill_in_editor "Fixed"
      click_button "Save"
    end

    assert_text "Fixed"
    assert_no_text "Tpyo"
    assert_selector "[data-message-edited]", text: "edited"
  end

  test "someone else's message is not offered for editing" do
    other = users(:two)
    @tool.collaborators.create!(user: other, role: "collaborator")
    @tool.chat.messages.create!(user: other, body: "<p>Not mine</p>")

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    assert_text "Not mine"
    assert_selector "[data-message-edit].hidden", visible: :all
  end

  private

  def chat_scroll_top
    evaluate_script("document.querySelector(\"[data-chat-target='messages']\").scrollTop")
  end

  def chat_distance_from_newest
    evaluate_script(<<~JS)
      (() => {
        const list = document.querySelector("[data-chat-target='messages']")
        return list.scrollHeight - list.scrollTop - list.clientHeight
      })()
    JS
  end

  def assert_at_newest_message
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "the chat isn't at its newest message" unless chat_distance_from_newest < 5
    end
  end

  def scroll_chat_to(top)
    execute_script("document.querySelector(\"[data-chat-target='messages']\").scrollTop = #{top}")
  end

  # Submits a genuinely blank body straight to the server (bypassing the
  # client-side isEmpty guard, which is exercised separately by "an empty
  # message can't be sent") and applies whatever turbo-stream comes back,
  # exactly like a real failed form submission would.
  def submit_blank_body
    # allow_forgery_protection is off in the test environment, so no CSRF
    # token is needed here (there's no csrf-token meta tag to read).
    page.execute_script(<<~JS)
      fetch(window.location.pathname + "/messages", {
        method: "POST",
        headers: {
          "Content-Type": "application/x-www-form-urlencoded",
          "Accept": "text/vnd.turbo-stream.html"
        },
        body: "message%5Bbody%5D="
      }).then(r => r.text()).then(html => Turbo.renderStreamMessage(html))
    JS
    sleep 0.3
  end

  # Clears through the editor the caret is actually in — the page can hold more
  # than one (the compose box and a message being rewritten).
  def fill_in_editor(text)
    editable = find("rhino-editor .ProseMirror")
    editable.click
    page.execute_script(<<~JS, editable)
      arguments[0].closest("rhino-editor").editor.commands.clearContent()
    JS
    editable.send_keys(text)
  end

  def click_send
    find("form.chat-form button[type=submit], button[type=submit][title='Send message']", match: :first).click
    wait_for_turbo
    sleep 0.3
  end

  test "on a touch screen a button of the message box works at the first tap, without having been in the box" do
    page.driver.browser.manage.window.resize_to(500, 900)
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 1)
    visit tool_chat_path(@tool)
    wait_for_stimulus "chat"
    execute_script("document.activeElement?.blur()")
    execute_script(<<~JS)
      window.tapped = 0
      document.querySelector("button[title='Attach files']").addEventListener("click", (event) => { window.tapped++; event.preventDefault(); event.stopImmediatePropagation() }, true)
    JS

    find("button[title='Attach files']").click

    assert_equal 1, evaluate_script("window.tapped")
    assert_equal "flex", evaluate_script("getComputedStyle(document.querySelector('.mobile-bottom-bar')).display")
  ensure
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "on a touch screen the bottom bar steps aside while a message is written, also while Send has the focus" do
    page.driver.browser.manage.window.resize_to(500, 900)
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 1)
    visit tool_chat_path(@tool)
    wait_for_stimulus "chat"
    assert page.evaluate_script("matchMedia('(pointer: coarse)').matches"), "touch isn't emulated"
    bar = "getComputedStyle(document.querySelector('.mobile-bottom-bar')).display"
    assert_equal "flex", page.evaluate_script(bar)

    find("form rhino-editor .ProseMirror").click
    assert_equal "none", page.evaluate_script(bar)

    page.execute_script("document.querySelector('form.chat-form button[type=submit], button[type=submit][title=\"Send message\"]').focus()")
    assert_equal "none", page.evaluate_script(bar)

    page.execute_script("document.activeElement.blur()")
    assert_equal "flex", page.evaluate_script(bar)
  ensure
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "on a phone a message's text runs the width of the row, and a closed emoji picker takes no taps" do
    @tool.chat.messages.create!(user: @user, body: "<p>#{"A long enough message to wrap on a phone. " * 4}</p>")
    page.driver.browser.manage.window.resize_to(390, 844)

    visit tool_chat_path(@tool)
    wait_for_stimulus "reactions"
    assert_text "A long enough message"

    # The hidden actions used to sit in the row, and took a third of it from the text
    row, text = page.evaluate_script(<<~JS)
      (() => {
        const message = document.querySelector(".chat-message")
        return [message.getBoundingClientRect().right, message.querySelector(".chat-message-text").getBoundingClientRect().right]
      })()
    JS
    assert_operator row - text, :<, 24, "the text stops #{(row - text).round}px short of the row's edge"

    # A picker that is laid out while closed sits over the messages, see-through, and reacts to a tap
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('.chat-reaction-picker')).display")
    assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('.chat-message-actions')).pointerEvents")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "an emoji put on a message shows for everyone, marked as yours for you" do
    colleague = users(:two)
    @tool.collaborators.create!(user: colleague, role: "collaborator")
    message = @tool.chat.messages.create!(user: colleague, body: "Standup at 2?")

    visit tool_chat_path(@tool)
    wait_for_stimulus "reactions"
    assert_no_text "No messages yet"

    within("##{ActionView::RecordIdentifier.dom_id(message)}") do
      # The hover bar is see-through until the pointer is on the message
      find("[title='Add a reaction']", visible: :all).execute_script("this.click()")
      find("[aria-label='React with 👍']").click
      assert_selector ".chat-reaction[aria-pressed='true']", text: /👍\s+1/
    end

    # A colleague's emoji arrives over the broadcast, and isn't marked as yours
    message.reactions.create!(user: colleague, emoji: "🎉")
    within("##{ActionView::RecordIdentifier.dom_id(message)}") do
      assert_selector ".chat-reaction[aria-pressed='false']", text: /🎉\s+1/

      find(".chat-reaction", text: "👍").click
      assert_no_selector ".chat-reaction", text: "👍"
    end
  end

  test "returning to unread messages shows the New divider and scrolls to it" do
    colleague = users(:two)
    @tool.collaborators.create!(user: colleague, role: "collaborator")
    @tool.chat.messages.create!(user: colleague, body: "<p>Read earlier</p>", created_at: 2.hours.ago)
    @tool.chat.mark_as_read_for!(@user)
    30.times do |index|
      @tool.chat.messages.create!(
        user: colleague,
        body: "<p>Unread #{index}</p><p>line two</p><p>line three</p>",
        created_at: (40 - index).minutes.ago
      )
    end

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    assert_selector ".chat-unread-divider", text: /\Anew\z/i
    in_sight = page.evaluate_script(<<~JS)
      (() => {
        const divider = document.querySelector(".chat-unread-divider")
        const list = document.querySelector("[data-chat-target='messages']")
        const a = divider.getBoundingClientRect(), b = list.getBoundingClientRect()
        return a.top >= b.top - 1 && a.bottom <= b.bottom + 1
      })()
    JS
    assert in_sight, "expected the New divider to be scrolled into view"
    assert_operator chat_distance_from_newest, :>, 100

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    assert_no_selector ".chat-unread-divider"
  end

  test "incoming messages while scrolled up show a pill that jumps to the newest message" do
    colleague = users(:two)
    @tool.collaborators.create!(user: colleague, role: "collaborator")
    30.times do |index|
      @tool.chat.messages.create!(user: colleague, body: "<p>Message #{index}</p><p>with</p><p>extra lines</p>")
    end

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    assert_selector "turbo-cable-stream-source[connected]", visible: :all
    assert_no_selector ".chat-new-messages-pill"

    scroll_chat_to 0
    @tool.chat.messages.create!(user: colleague, body: "<p>First arrival</p>")
    assert_selector ".chat-new-messages-pill", text: "1 new message"

    @tool.chat.messages.create!(user: colleague, body: "<p>Second arrival</p>")
    assert_selector ".chat-new-messages-pill", text: "2 new messages"

    find(".chat-new-messages-pill").click
    assert_at_newest_message
    assert_no_selector ".chat-new-messages-pill"
  end

  test "clicking a reply quote scrolls to and highlights the original message" do
    colleague = users(:two)
    @tool.collaborators.create!(user: colleague, role: "collaborator")
    original = @tool.chat.messages.create!(user: colleague, body: "<p>Start of the thread</p>", created_at: 1.hour.ago)
    25.times do |index|
      @tool.chat.messages.create!(user: colleague, body: "<p>Filler #{index}</p><p>more</p><p>lines</p>", created_at: (50 - index).minutes.ago)
    end
    reply = @tool.chat.messages.create!(user: @user, body: "<p>Answering that</p>", reply_to: original)

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    assert_at_newest_message

    within("##{ActionView::RecordIdentifier.dom_id(reply)}") do
      find("button.chat-reply-quote").click
    end

    assert_selector "[data-message-id='#{original.id}'][data-found]"
    in_sight = page.evaluate_script(<<~JS, original.id)
      ((id) => {
        const msg = document.querySelector(`[data-message-id='${id}']`)
        const list = document.querySelector("[data-chat-target='messages']")
        const a = msg.getBoundingClientRect(), b = list.getBoundingClientRect()
        return a.top >= b.top - 1 && a.bottom <= b.bottom + 1
      })(arguments[0])
    JS
    assert in_sight, "expected the quoted message to be scrolled into view"
  end

  test "picking files twice keeps both, and pasting or dropping a file attaches it" do
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    dir = Dir.mktmpdir
    first_path = File.join(dir, "first.txt").tap { |file| File.write(file, "one") }
    second_path = File.join(dir, "second.txt").tap { |file| File.write(file, "two") }

    find("[data-chat-target='fileInput']", visible: :all).attach_file(first_path, make_visible: true)
    assert_selector "[data-filename]", text: "first.txt"

    find("[data-chat-target='fileInput']", visible: :all).attach_file(second_path, make_visible: true)
    assert_selector "[data-filename]", text: "first.txt"
    assert_selector "[data-filename]", text: "second.txt"

    # Picking the same file again does not duplicate it
    find("[data-chat-target='fileInput']", visible: :all).attach_file(first_path, make_visible: true)
    assert_selector "[data-filename]", text: "first.txt", count: 1

    # Pasting text alongside a PNG (as Word/Excel do) does not attach the PNG
    page.execute_script(<<~JS)
      const editor = document.querySelector("form rhino-editor .ProseMirror")
      const dt = new DataTransfer()
      dt.setData("text/plain", "Copied cells")
      dt.items.add(new File(["png"], "sheet.png", { type: "image/png" }))
      const paste = new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: dt })
      editor.dispatchEvent(paste)
    JS
    assert_no_selector "[data-chat-target='filePreview'] img[alt='sheet.png']"

    page.execute_script(<<~JS)
      const editor = document.querySelector("form rhino-editor .ProseMirror")
      const dt = new DataTransfer()
      dt.items.add(new File(["png"], "", { type: "image/png" }))
      const paste = new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: dt })
      editor.dispatchEvent(paste)
    JS
    assert_selector "[data-chat-target='filePreview'] img[alt='pasted-image.png']"

    # Dropping an empty untyped entry (a folder) or dragging within the document attaches nothing
    page.execute_script(<<~JS)
      const chat = document.querySelector("[data-controller~='chat']")
      const folderDt = new DataTransfer()
      folderDt.items.add(new File([], "Folder", { type: "" }))
      chat.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: folderDt }))

      const internalDt = new DataTransfer()
      internalDt.items.add(new File(["img"], "in-page.png", { type: "image/png" }))
      chat.dispatchEvent(new DragEvent("dragstart", { bubbles: true, cancelable: true, dataTransfer: internalDt }))
      chat.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: internalDt }))
      chat.dispatchEvent(new DragEvent("dragend", { bubbles: true, cancelable: true }))
    JS
    assert_no_selector "[data-filename]", text: "Folder"
    assert_no_selector "[data-chat-target='filePreview'] img[alt='in-page.png']"

    page.execute_script(<<~JS)
      const chat = document.querySelector("[data-controller~='chat']")
      const dt = new DataTransfer()
      dt.items.add(new File(["hello"], "dropped.txt", { type: "text/plain" }))
      chat.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: dt }))
    JS
    assert_selector "[data-filename]", text: "dropped.txt"
    assert_selector "[data-filename]", text: "first.txt"
    assert_selector "[data-filename]", text: "second.txt"
  end

  test "the header on a phone shows no faces of members who aren't here" do
    4.times do |i|
      member = User.create!(first_name: "Team", last_name: "M#{i}", email_address: "phone-member-#{i}@example.com", password: "password123")
      @tool.collaborators.create!(user: member, role: "collaborator")
    end
    page.driver.browser.manage.window.resize_to(390, 844)

    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"

    assert_selector ".tool-topbar .tool-member-face", visible: :hidden, count: 4
    assert_no_selector ".tool-topbar .tool-member-face"
    assert_no_selector ".tool-topbar .tool-member-more"
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
