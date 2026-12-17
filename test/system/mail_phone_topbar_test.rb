# frozen_string_literal: true

require "application_system_test_case"

# The mailbox on a phone (390px): a long account name and a long folder name in the bar,
# and previews that start with characters nobody sees
class MailPhoneTopbarTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @tool.update!(name: "sem@goedknegt.net")
    @account = mails_accounts(:primary)
    @account.update!(synced_folders: [ "INBOX", "Sent", "Archiveren" ].to_json)
    # A preheader the way shops write them: a no-break space, a joiner and a zero-width
    # non-joiner before the first word
    @padded = @account.messages.create!(
      message_id: "<padded@example.com>", thread_id: "thread-padded", uid: 900,
      subject: "Update over je bestelling", from_address: "no-reply@example.com", from_name: "Team Vinted",
      to_addresses: [ "testuser@example.com" ].to_json,
      body_plain: " ͏‌ Beste, Je bestelling is onderweg!",
      folder: "Archiveren", read: true, sent_at: 1.hour.ago
    )
    @plain = @account.messages.create!(
      message_id: "<plain@example.com>", thread_id: "thread-plain", uid: 901,
      subject: "Je pakket wordt vandaag bezorgd", from_address: "go@example.com", from_name: "Vinted Go",
      to_addresses: [ "testuser@example.com" ].to_json,
      body_plain: "Hey Sem, Maak je klaar om je pakket op te halen.",
      folder: "Archiveren", read: true, sent_at: 2.hours.ago
    )
    sign_in_as @user
    page.current_window.resize_to(390, 844)
  end

  test "the bar on a phone has room for the folder, and nothing in it lies over anything else" do
    visit tool_mails_path(@tool, folder: "Archiveren")
    wait_for_turbo
    page.save_screenshot(Rails.root.join("tmp/screenshots/mail-phone-topbar.png").to_s)

    picker = find(".mail-folder-picker-button")
    assert_text "Archiveren"

    layout = page.evaluate_script(<<~JS)
      (() => {
        const bar = document.querySelector(".mail-topbar")
        const rect = (el) => el.getBoundingClientRect()
        const visible = [...bar.querySelectorAll(".mail-folder-picker-button, .mail-view-switch, .tool-topbar-actions > *")]
          .filter((el) => { const r = rect(el); return r.width > 0 && r.height > 0 && getComputedStyle(el).visibility !== "hidden" })
        const overlaps = []
        for (let i = 0; i < visible.length; i++) {
          for (let j = i + 1; j < visible.length; j++) {
            const a = rect(visible[i]), b = rect(visible[j])
            if (visible[i].contains(visible[j]) || visible[j].contains(visible[i])) continue
            const x = Math.min(a.right, b.right) - Math.max(a.left, b.left)
            const y = Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top)
            if (x > 0.5 && y > 0.5) overlaps.push(`${visible[i].className} / ${visible[j].className}`)
          }
        }
        const label = bar.querySelector(".mail-folder-picker-button .truncate")
        const barRect = rect(bar)
        return {
          overlaps,
          labelCut: label.scrollWidth > label.clientWidth + 1,
          outside: visible.filter((el) => rect(el).right > barRect.right + 0.5 || rect(el).left < barRect.left - 0.5).map((el) => el.className)
        }
      })()
    JS

    assert_empty layout["overlaps"], "nothing in the bar lies over anything else"
    assert_empty layout["outside"], "everything in the bar stays inside it"
    assert_not layout["labelCut"], "the folder's name is whole"

    # The account is named in the folder menu, where the folders are
    picker.click
    assert_selector "#mail-folder-menu-#{@tool.id}:popover-open", text: "sem@goedknegt.net"
  end

  test "a preview that starts with characters nobody sees starts with its first word" do
    visit tool_mails_path(@tool, folder: "Archiveren")
    wait_for_turbo

    previews = all(".mail-list-preview").map { |preview| page.evaluate_script("arguments[0].textContent", preview) }
    padded = previews.find { |text| text.include?("Beste") }
    assert padded, "the padded mail is listed"
    assert padded.start_with?("Beste"), "the preview starts with its first word: #{padded.inspect}"

    starts = all(".mail-list-preview").map { |preview| preview.evaluate_script("this.getBoundingClientRect().left").round }
    assert_equal 1, starts.uniq.size, "every preview starts at the same place"
  end

  test "on a phone the reply bar stays one line high and notes open in a bottom sheet over the mail" do
    @user.update!(locale: "nl")
    conversation = @account.messages.create!(
      message_id: "<phone-notes@example.com>",
      thread_id: "thread-phone-notes",
      uid: 902,
      subject: "Kwartaaloverzicht bespreken",
      from_address: "colleague@example.com",
      from_name: "Collega",
      to_addresses: [ "testuser@example.com", "finance@example.com" ].to_json,
      body_plain: "Kunnen we deze week de cijfers doornemen?",
      folder: "INBOX",
      read: true,
      sent_at: 30.minutes.ago
    )
    @account.notes.create!(
      thread_key: conversation.thread_key,
      user: @user,
      body: "Even wachten op reactie van finance",
      status: "waiting_on_other"
    )

    visit tool_mail_path(@tool, conversation, folder: "inbox")
    wait_for_turbo
    wait_for_stimulus "mail-notes-sheet", "aside.mail-notes-aside"

    # Reply bar: Reply field and Reply All button have the same height (within 1px) and one line each
    assert_selector ".mail-reply-field", text: "Beantwoorden…"
    assert_selector ".mail-reply-all[aria-label='Allen beantwoorden']"
    assert_no_selector ".mail-reply-all[title]"

    reply_metrics = page.evaluate_script(<<~JS)
      (() => {
        const reply = document.querySelector(".mail-reply-field")
        const replyAll = document.querySelector(".mail-reply-all")
        const label = document.querySelector(".mail-reply-field-label")
        const replyRect = reply.getBoundingClientRect()
        const replyAllRect = replyAll.getBoundingClientRect()
        const range = document.createRange()
        range.selectNodeContents(label)
        return {
          replyHeight: replyRect.height,
          replyAllHeight: replyAllRect.height,
          labelLines: range.getClientRects().length
        }
      })()
    JS
    assert_in_delta reply_metrics["replyHeight"], reply_metrics["replyAllHeight"], 1.0,
      "Expected reply field and Reply All button to match height"
    assert_operator reply_metrics["replyHeight"], :<=, 48, "Expected reply field to stay one line high"
    assert_operator reply_metrics["replyAllHeight"], :<=, 48, "Expected Reply All button to stay one line high"
    assert_equal 1, reply_metrics["labelLines"], "Expected reply label not to wrap"

    # No drawer bar above the mail; reader sits directly under the header, status chip shows in the heading
    assert_no_selector ".mail-notes-drawer-toggle", visible: true
    assert_no_selector "aside.mail-notes-aside", visible: true
    assert_selector ".mail-reading-head .badge", text: "Wacht op ander", visible: true

    placement = page.evaluate_script(<<~JS)
      (() => {
        const header = document.querySelector(".mail-detail-header").getBoundingClientRect()
        const reader = document.querySelector(".mail-message-in").getBoundingClientRect()
        return { headerBottom: header.bottom, readerTop: reader.top }
      })()
    JS
    assert_in_delta placement["headerBottom"], placement["readerTop"], 2.0,
      "Expected the mail reader to begin directly beneath the detail header"

    # Toolbar button shows count and opens the bottom sheet without moving the mail behind it
    assert_selector ".mail-notes-open-btn[title='Notities'][aria-label='1 notitie']", visible: true
    assert_selector ".mail-notes-open-btn .mail-notes-open-count", text: "1"

    find(".mail-notes-open-btn").click
    assert_selector "aside.mail-notes-aside:popover-open[role='dialog'][aria-modal='true']", visible: true

    sheet_metrics = page.evaluate_script(<<~JS)
      (() => {
        const reader = document.querySelector(".mail-message-in").getBoundingClientRect()
        const sheet = document.querySelector("aside.mail-notes-aside")
        const sheetRect = sheet.getBoundingClientRect()
        const scrollRect = sheet.querySelector(".mail-notes-aside-scroll").getBoundingClientRect()
        const formRect = sheet.querySelector(".mail-notes-aside-form").getBoundingClientRect()
        const chipTops = [...sheet.querySelectorAll(".mail-status-segment-btn")].map((btn) => btn.getBoundingClientRect().top)
        return {
          readerTop: reader.top,
          focusedInside: sheet.contains(document.activeElement),
          chipTops,
          formAtBottom: formRect.top >= scrollRect.bottom - 2 && formRect.bottom <= sheetRect.bottom + 2
        }
      })()
    JS
    assert_in_delta placement["readerTop"], sheet_metrics["readerTop"], 1.0,
      "Expected opening the notes sheet not to shift the mail underneath"
    assert sheet_metrics["focusedInside"], "Expected focus to move inside the notes sheet when opened"
    assert_equal 4, sheet_metrics["chipTops"].size
    assert_operator sheet_metrics["chipTops"].max - sheet_metrics["chipTops"].min, :<=, 2.0,
      "Expected all four status chips on one horizontal row"
    assert sheet_metrics["formAtBottom"], "Expected the note input form anchored at the bottom of the sheet"
    assert_selector "aside.mail-notes-aside .mail-note-body", text: "Even wachten op reactie van finance"

    # Adding a note keeps the sheet open with the new note
    within("aside.mail-notes-aside") do
      fill_in "Notitie toevoegen", with: "Herinnering gestuurd"
      click_button "Notitie toevoegen"
    end
    wait_for_turbo

    assert_selector "aside.mail-notes-aside:popover-open[role='dialog'][aria-modal='true']", visible: true
    assert_selector "aside.mail-notes-aside .mail-note-body", text: "Herinnering gestuurd"
    assert_selector ".mail-notes-open-btn[aria-label='2 notities'] .mail-notes-open-count", text: "2"

    # Close button closes the sheet and returns focus to the toolbar button
    find("aside.mail-notes-aside .mail-notes-sheet-close").click
    assert_no_selector "aside.mail-notes-aside:popover-open"
    assert_no_selector "aside.mail-notes-aside[role='dialog']"
    assert_no_selector "aside.mail-notes-aside[aria-modal]"
    assert_selector "#mail-notes-open-#{@tool.id}:focus"

    # Re-open and close with Escape, returning focus to the toolbar button
    find(".mail-notes-open-btn").click
    assert_selector "aside.mail-notes-aside:popover-open[role='dialog'][aria-modal='true']", visible: true
    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "aside.mail-notes-aside:popover-open"
    assert_selector "#mail-notes-open-#{@tool.id}:focus"
  end

  test "on a phone deleting a note reopens the sheet after cancel and keeps it open after confirm" do
    conversation = @account.messages.create!(
      message_id: "<phone-notes-delete@example.com>",
      thread_id: "thread-phone-notes-delete",
      uid: 904,
      subject: "Follow up on invoice",
      from_address: "billing@example.com",
      from_name: "Billing",
      to_addresses: [ "testuser@example.com" ].to_json,
      body_plain: "Please confirm receipt.",
      folder: "INBOX",
      read: true,
      sent_at: 20.minutes.ago
    )
    first_note = @account.notes.create!(
      thread_key: conversation.thread_key,
      user: @user,
      body: "Check with accounting"
    )

    visit tool_mail_path(@tool, conversation, folder: "inbox")
    wait_for_turbo
    wait_for_stimulus "mail-notes-sheet", "aside.mail-notes-aside"

    find(".mail-notes-open-btn").click
    assert_selector "aside.mail-notes-aside:popover-open", visible: true

    # Cancelling the confirmation dialog reopens the sheet and keeps the note
    find("#mails_note_#{first_note.id} .mail-notes-timeline-menu").click
    find("[role=menuitem]", text: "Delete note").click
    within("dialog#turbo-confirm-dialog[open]") do
      assert_text "Delete this note?"
      click_on "Cancel"
    end

    assert_selector "aside.mail-notes-aside:popover-open", visible: true
    assert_selector "#mails_note_#{first_note.id}", text: "Check with accounting"

    # Add a note so ?notes=open is already in the URL (morph path on subsequent delete)
    within("aside.mail-notes-aside") do
      fill_in "Add a note", with: "Second note in session"
      click_button "Add note"
    end
    wait_for_turbo
    assert_selector "aside.mail-notes-aside:popover-open", visible: true

    # Cancel again when ?notes=open is already in the URL
    find("#mails_note_#{first_note.id} .mail-notes-timeline-menu").click
    find("[role=menuitem]", text: "Delete note").click
    within("dialog#turbo-confirm-dialog[open]") { click_on "Cancel" }

    assert_selector "aside.mail-notes-aside:popover-open", visible: true
    assert_selector "#mails_note_#{first_note.id}"

    # Confirming deletes the note and leaves the sheet open even when ?notes=open was already in the URL
    find("#mails_note_#{first_note.id} .mail-notes-timeline-menu").click
    find("[role=menuitem]", text: "Delete note").click
    within("dialog#turbo-confirm-dialog[open]") { click_on "Delete" }
    wait_for_turbo

    assert_selector "aside.mail-notes-aside:popover-open", visible: true
    assert_no_selector "#mails_note_#{first_note.id}"
    assert_selector "aside.mail-notes-aside .mail-note-body", text: "Second note in session"
  end

  test "an HTML mail iframe shrinks when widened and leaves no long blank scroll below the last message" do
    paragraphs = 14.times.map do |i|
      "<p>Paragraaf #{i + 1}: Deze HTML-mail heeft genoeg doorlopende tekst om bij een smalle breedte " \
        "op aanzienlijk meer regels af te breken dan bij 390 pixels breedte, zodat het iframe na het verbreden " \
        "terug moet krimpen naar de werkelijke hoogte van de inhoud.</p>"
    end.join
    html_mail = @account.messages.create!(
      message_id: "<phone-html-shrink@example.com>",
      thread_id: "thread-phone-html-shrink",
      uid: 903,
      subject: "Lange HTML-nieuwsbrief",
      from_address: "newsletter@example.com",
      from_name: "Nieuwsbrief",
      to_addresses: [ "testuser@example.com" ].to_json,
      body_html: "<style>html, body { height: 100%; }</style><div>#{paragraphs}</div>",
      folder: "INBOX",
      read: true,
      sent_at: 15.minutes.ago
    )

    # Start narrower so the HTML mail wraps taller first
    page.current_window.resize_to(320, 844)
    visit tool_mail_path(@tool, html_mail, folder: "inbox")
    wait_for_turbo

    narrow_height = nil
    page.document.synchronize(10) do
      narrow = page.evaluate_script(<<~JS)
        (() => {
          const frame = document.querySelector(".email-frame iframe")
          const doc = frame?.contentDocument
          if (!frame || !doc?.body) return null
          return {
            iframeHeight: frame.getBoundingClientRect().height,
            contentHeight: doc.documentElement.getBoundingClientRect().height
          }
        })()
      JS
      unless narrow && narrow["iframeHeight"].to_f > 200 &&
             (narrow["iframeHeight"].to_f - narrow["contentHeight"].to_f).abs <= 4
        raise Capybara::ExpectationNotMet, "iframe has not sized yet: #{narrow.inspect}"
      end
      narrow_height = narrow["iframeHeight"].to_f
    end

    # Widen to 390px and wait for the iframe height to shrink and stabilize at its content height
    page.current_window.resize_to(390, 844)
    metrics = nil
    page.document.synchronize(10) do
      metrics = page.evaluate_script(<<~JS)
        (() => {
          const frame = document.querySelector(".email-frame iframe")
          const doc = frame?.contentDocument
          if (!frame || !doc?.body) return null
          const scroller = document.querySelector(".mail-message-in")
          scroller.scrollTop = scroller.scrollHeight
          const lastMessage = document.querySelector(".mail-message:last-child").getBoundingClientRect()
          const replyBar = document.querySelector(".mail-reply-bar").getBoundingClientRect()
          return {
            iframeHeight: frame.getBoundingClientRect().height,
            contentHeight: doc.documentElement.getBoundingClientRect().height,
            gap: replyBar.top - lastMessage.bottom,
            replyBarHeight: replyBar.height
          }
        })()
      JS
      unless metrics && metrics["iframeHeight"] < narrow_height - 10 &&
             (metrics["iframeHeight"] - metrics["contentHeight"]).abs <= 4
        raise Capybara::ExpectationNotMet, "iframe has not shrunk to content height yet: #{metrics.inspect}"
      end
    end

    # Confirm ResizeObserver stays settled and does not oscillate
    settled_height = page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      requestAnimationFrame(() => requestAnimationFrame(() => {
        const frame = document.querySelector(".email-frame iframe")
        done(frame ? frame.getBoundingClientRect().height : 0)
      }))
    JS
    assert_in_delta metrics["iframeHeight"], settled_height, 1.0,
      "Expected iframe height to stay stable without oscillating"

    assert_operator narrow_height, :>, metrics["iframeHeight"],
      "Expected the iframe to shrink after widening from 320px to 390px"
    assert_in_delta metrics["contentHeight"], metrics["iframeHeight"], 4.0,
      "Expected iframe height to match the email's content height"
    assert_operator metrics["gap"], :<=, metrics["replyBarHeight"],
      "Expected no large blank space between the last message and the reply bar when scrolled to the bottom"
  ensure
    page.current_window.resize_to(390, 844)
  end
end
