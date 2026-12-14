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
end
