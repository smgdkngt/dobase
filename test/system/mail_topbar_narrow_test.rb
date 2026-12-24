# frozen_string_literal: true

require "application_system_test_case"

# A phone's mail header: the mailbox's name, the folder you are in, the List | Board
# switch, how the sync goes, the search, Compose and the ⋯ menu, side by side without
# one lying over the other (the folder name ran through the switch, "Syncing..." into
# the search: Sem's iPhone, 17 December 2026).
class MailTopbarNarrowTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @user.update!(locale: "nl")
    sign_in_as(@user)
    tools(:my_mail).update!(name: "Sem's mailbox at work")
    mails_accounts(:primary).update!(sync_status: "syncing",
      synced_folders: [ "INBOX", "Sent", "Archive", "Receipts and invoices from last year" ])
  end

  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
  end

  [ 320, 390, 500 ].product([ "drafts", "Receipts and invoices from last year" ]).each do |width, folder|
    test "at #{width} pixels the mail header's parts don't lie over each other in #{folder}" do
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: 844, deviceScaleFactor: 1, mobile: false)
      visit tool_mails_path(tools(:my_mail), folder: folder)
      assert_selector ".mail-topbar .sync-status[data-state='syncing']"

      boxes = page.evaluate_script(<<~JS)
        (() => {
          const bar = document.querySelector(".mail-topbar")
          const parts = {
            title: ".mail-topbar-title",
            folder: ".mail-folder-picker-button",
            switch: ".mail-view-switch",
            sync: ".sync-status",
            search: ".mail-search",
            compose: ".tool-topbar-actions .btn-primary",
            more: ".tool-topbar-more"
          }
          return Object.fromEntries(Object.entries(parts).map(([name, selector]) => {
            const { left, right, top, bottom, width } = bar.querySelector(selector).getBoundingClientRect()
            return [ name, { left, right, top, bottom, width } ]
          }))
        })()
      JS

      # Only the mailbox's name may give way altogether, to the folder you are in
      boxes.each { |name, box| assert_operator box["width"], :>, 0, "#{name} is gone" unless name == "title" }
      boxes.to_a.combination(2).each do |(a, box_a), (b, box_b)|
        # A pixel wide is there for a screen reader only: the mailbox's name, on a phone
        next if box_a["width"] <= 1 || box_b["width"] <= 1
        apart = box_a["right"] <= box_b["left"] + 0.5 || box_b["right"] <= box_a["left"] + 0.5 ||
                box_a["bottom"] <= box_b["top"] + 0.5 || box_b["bottom"] <= box_a["top"] + 0.5
        assert apart, "#{a} #{box_a} lies over #{b} #{box_b}"
      end
      boxes.each_value do |box|
        assert_operator box["left"], :>=, 0, boxes
        assert_operator box["right"], :<=, width, boxes
      end

      # What is in the folder's button stays inside it: the name, its count, the arrow
      assert find(".mail-folder-picker-button").evaluate_script(<<~JS), "the folder's count or arrow spills out of its button"
        [ ...this.children ].every(child => {
          const inner = child.getBoundingClientRect(), outer = this.getBoundingClientRect()
          return inner.left >= outer.left - 0.5 && inner.right <= outer.right + 0.5
        })
      JS
      assert_selector ".mail-topbar .mail-folder-count" if folder == "drafts"
      # At 500 pixels there is room for all of it
      if folder != "drafts" && width < 500
        label = find(".mail-folder-picker-button .truncate")
        assert label.evaluate_script("this.scrollWidth > this.clientWidth"), "the folder's name is cut short with an ellipsis"
      end

      assert_selector ".mail-topbar .sync-status .sync-status-dot", visible: true
      words = find(".mail-topbar .sync-status-text", visible: :all).evaluate_script("this.getBoundingClientRect().width")
      assert_operator words, :<=, 1, "a narrow header says how the sync goes by its dot" if width < 500
    end
  end
end
