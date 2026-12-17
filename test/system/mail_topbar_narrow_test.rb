# frozen_string_literal: true

require "application_system_test_case"

# A phone's mail header: the mailbox's name, the folder you are in, the List | Board
# switch, how the sync goes, the search, Compose and the ⋯ menu, side by side without
# one lying over the other (the folder name ran through the switch, "Syncing..." into
# the search: Sem's iPhone, 17 December 2026).
class MailTopbarNarrowTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    sign_in_as(@user)
    tools(:my_mail).update!(name: "Sem's mailbox at work")
    mails_accounts(:primary).update!(sync_status: "syncing",
      synced_folders: [ "INBOX", "Sent", "Archive", "Receipts and invoices from last year" ])
  end

  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
  end

  [ 320, 390 ].each do |width|
    test "at #{width} pixels the mail header's parts don't lie over each other" do
      page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: 844, deviceScaleFactor: 1, mobile: false)
      visit tool_mails_path(tools(:my_mail), folder: "Receipts and invoices from last year")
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

      boxes.to_a.combination(2).each do |(a, box_a), (b, box_b)|
        next if box_a["width"].zero? || box_b["width"].zero?
        apart = box_a["right"] <= box_b["left"] + 0.5 || box_b["right"] <= box_a["left"] + 0.5 ||
                box_a["bottom"] <= box_b["top"] + 0.5 || box_b["bottom"] <= box_a["top"] + 0.5
        assert apart, "#{a} #{box_a} lies over #{b} #{box_b}"
      end
      boxes.each_value { |box| assert_operator box["right"], :<=, width, boxes }

      label = find(".mail-folder-picker-button .truncate")
      assert label.evaluate_script("this.scrollWidth > this.clientWidth"), "the folder's name is cut short with an ellipsis"
      assert_selector ".mail-topbar .sync-status .sync-status-dot", visible: true
    end
  end
end
