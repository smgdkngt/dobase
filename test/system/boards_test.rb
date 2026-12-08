# frozen_string_literal: true

require "application_system_test_case"

class BoardsTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @tool = tools(:project_board)
    sign_in_as(@user)
  end

  test "viewing the board shows columns and cards" do
    visit tool_board_path(@tool)

    assert_text "To Do"
    assert_text "In Progress"
    assert_text "Done"
    assert_text "First task"
    assert_text "Second task"
    assert_text "Third task"
  end

  test "entering and exiting reorder mode" do
    visit tool_board_path(@tool)

    find("button[aria-label='More actions for #{@tool.name}']").click
    find(".context-menu [role=menuitem]", text: "Reorder").click

    assert_current_path tool_board_path(@tool, reorder: 1)
    assert_selector "a", text: "Done"

    click_on "Done"

    assert_current_path tool_board_path(@tool)
  end

  test "adding a new column" do
    visit tool_board_path(@tool)

    find("button[aria-label='More actions for #{@tool.name}']").click
    find(".context-menu [role=menuitem]", text: "Add column").click
    assert_selector "dialog[id^='add-column-modal'][open]", wait: 5

    within "dialog[id^='add-column-modal']" do
      fill_in "Column name", with: "New Column Name"
      click_on "Add Column"
    end

    assert_no_selector "dialog[open]", wait: 5

    assert_text "New Column Name"
  end

  test "the comment box shows its own placeholder" do
    visit tool_board_path(@tool)
    open_card(cards(:first_task))

    within "dialog[open]" do
      assert_selector ".rich-text-input [data-placeholder='Write a comment...']"
    end
  end

  test "opening card detail dialog" do
    visit tool_board_path(@tool)
    open_card(cards(:first_task))

    within "dialog[open]" do
      assert_text "First task"
      assert_selector "dt", text: "Column"
      assert_selector "dt", text: "Assignee"
    end
  end

  test "editing card title inline" do
    visit tool_board_path(@tool)
    card = cards(:first_task)
    open_card(card)

    within "dialog[open]" do
      find("[data-board-card-target='titleDisplay']").click
      title_input = find("[data-board-card-target='titleInput']")
      title_input.fill_in with: "Updated Title"
      title_input.native.send_keys(:return)

      sleep 0.5
    end

    assert_equal "Updated Title", card.reload.title
  end

  test "closing card dialog" do
    visit tool_board_path(@tool)
    open_card(cards(:first_task))

    within "dialog[open]" do
      assert_text "First task"
      find("[title='Close']").click
    end

    assert_no_selector "dialog[open]"
  end

  test "deleting a card" do
    visit tool_board_path(@tool)
    card = cards(:first_task)
    open_card(card)

    within "dialog.card-sheet" do
      find("button[aria-label='More actions for #{card.title}']").click
    end
    find(".context-menu [role=menuitem]", text: "Delete card").click

    # Custom turbo confirm dialog
    within "dialog#turbo-confirm-dialog" do
      find("button[value='confirm']").click
    end

    assert_no_text "First task", wait: 5
    assert_raises(ActiveRecord::RecordNotFound) { card.reload }
  end

  test "adding a new card" do
    visit tool_board_path(@tool)

    within ".board-column", match: :first do
      click_on "Add card"

      title_input = find("textarea[name='card[title]']")
      title_input.fill_in with: "My New Card"
      title_input.native.send_keys(:return)
    end

    assert_text "My New Card"
    assert Boards::Card.exists?(title: "My New Card")
  end

  test "a card moves to another column from its own dialog, without dragging" do
    card = cards(:first_task)
    visit tool_board_path(@tool, card: card.id)
    assert_selector "dialog[open] h2", text: "First task"

    within("dialog[open]") { find("button[data-card-prop='column']").click }
    find(".card-prop-menu:popover-open [role=menuitem]", text: "Done").click

    within("dialog[open]") do
      assert_selector ".card-sheet-column", text: "Done"
      assert_selector "h2", text: "First task"
    end
    assert_equal columns(:done), card.reload.column

    within("#board-column-#{columns(:done).id}") { assert_text "First task" }
    assert_selector "#board-card-#{card.id}[aria-current]"
  end

  test "an open card is a sheet beside the board, which stays in use, and Escape closes it on the card" do
    first = cards(:first_task)
    second = cards(:second_task)
    visit tool_board_path(@tool)
    open_card(first)

    assert_equal false, page.evaluate_script("document.querySelector('dialog.card-sheet').matches(':modal')")
    sheet = page.evaluate_script("document.querySelector('dialog.card-sheet').getBoundingClientRect().toJSON()")
    board = page.evaluate_script("document.querySelector('.board-columns').getBoundingClientRect().toJSON()")
    assert_operator board["right"], :<=, sheet["left"] + 1, "The columns are beside the sheet, not under it"

    find("#board-card-#{second.id}").click
    assert_selector "dialog[open] h2", text: second.title
    assert_selector "#board-card-#{second.id}[aria-current]"

    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "dialog[open]"
    assert_selector "#board-card-#{second.id}:focus"
  end

  test "a card stays open while a card is added in a column beside it" do
    card = cards(:first_task)
    visit tool_board_path(@tool)
    open_card(card)

    within("#board-column-#{columns(:done).id}") do
      click_on "Add card"
      find("textarea[name='card[title]']").send_keys("Added beside", :enter)
      assert_selector ".board-card", text: "Added beside"
    end
    assert_selector "dialog.card-sheet[open] h2", text: card.title
    assert_selector "#board-card-#{card.id}[aria-current]"
  end

  test "an overdue card says so in the danger colour, a card due soon by weight" do
    cards(:first_task).update!(due_date: Date.current - 1)
    cards(:second_task).update!(due_date: Date.current + 1)
    visit tool_board_path(@tool)

    assert_selector "#board-card-#{cards(:first_task).id} .board-card-due.is-overdue"
    assert_selector "#board-card-#{cards(:second_task).id} .board-card-due.is-soon:not(.is-overdue)"
    open_card(cards(:first_task))
    assert_selector "dialog[open] button[data-card-prop='due'].is-overdue", text: "Overdue"
  end

  test "a card's assignee, due date and label change from the sheet, and the board shows them" do
    card = cards(:first_task)
    @tool.collaborators.create!(user: users(:two), role: "collaborator")
    visit tool_board_path(@tool, card: card.id)
    assert_selector "dialog[open] h2", text: card.title

    find("dialog[open] button[data-card-prop='label']").click
    find(".card-prop-menu:popover-open [role=menuitem]", text: "Green").click
    assert_selector "dialog[open] button[data-card-prop='label']", text: "Green"
    assert_selector "dialog[open] button[data-card-prop='label']:focus"
    assert_selector "#board-card-#{card.id} .board-card-label[title='Green']"

    find("dialog[open] button[data-card-prop='due']").click
    find(".card-prop-menu:popover-open [role=menuitem]", text: "Tomorrow").click
    assert_selector "dialog[open] button[data-card-prop='due']", text: I18n.l(Date.tomorrow, format: :day_and_year)
    assert_selector "#board-card-#{card.id} .board-card-due.is-soon"

    find("dialog[open] button[data-card-prop='assignee']").click
    find(".card-prop-menu:popover-open [role=menuitem]", text: users(:two).name).click
    assert_selector "dialog[open] button[data-card-prop='assignee']", text: users(:two).name

    card.reload
    assert_equal [ "green", Date.tomorrow, users(:two) ], [ card.color, card.due_date, card.assigned_user ]
  end

  test "a message made on the page still shows after the one the page came with was dismissed" do
    rename_board_to "Roadmap"
    assert_text "Roadmap updated successfully."
    wait_for_stimulus "flash"
    find("button[aria-label='Dismiss message']").click
    assert_no_text "Roadmap updated successfully."
    wait_for_stimulus "board"

    cards(:second_task).destroy!
    find("[data-card-id='#{cards(:second_task).id}']").click

    assert_text "This card no longer exists."
  end

  test "a notice doesn't come back with the page on Back" do
    rename_board_to "Roadmap"
    assert_text "Roadmap updated successfully."

    find(".sidebar a", text: "My Files").click
    assert_selector "h1", text: "My Files"
    page.go_back

    assert_selector "h1", text: "Roadmap"
    assert_no_text "Roadmap updated successfully.", wait: 0
  end

  test "a card is dragged to a new place with the mouse, right away" do
    first, second = cards(:first_task), cards(:second_task)
    visit tool_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "sortable", "#column-#{columns(:todo).id}-cards"

    dragged = find("[data-card-id='#{first.id}']").native
    onto = find("[data-card-id='#{second.id}']").native
    page.driver.browser.action.click_and_hold(dragged).move_by(0, 10).move_by(0, 20).move_to(onto, 0, 10).move_by(0, 5).release.perform

    assert_db_change(-> { first.reload.position == 1 && second.reload.position == 0 })
    assert_equal [ second.id, first.id ], card_ids_in(columns(:todo))
    assert_no_selector "dialog[open]"
  end

  test "on a touch screen a swipe over a card leaves it where it is, and a held card can be dragged" do
    first, second = cards(:first_task), cards(:second_task)
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 1)
    visit tool_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "sortable", "#column-#{columns(:todo).id}-cards"

    from = centre_of("[data-card-id='#{first.id}']")
    to = centre_of("[data-card-id='#{second.id}']")
    to[:y] += 12

    # A swipe: the finger moves as soon as it is down. One command, so that a busy
    # machine can't turn it into a finger that rests first.
    page.driver.browser.execute_cdp("Input.synthesizeScrollGesture", x: from[:x], y: from[:y],
      yDistance: to[:y] - from[:y], speed: 400, gestureSourceType: "touch", preventFling: true)
    sleep 0.5
    assert_equal [ first.id, second.id ], card_ids_in(columns(:todo))
    assert_equal [ 0, 1 ], [ first.reload.position, second.reload.position ]

    # Holding the card first picks it up
    touch_drag(from, to, hold: 0.4)
    assert_db_change(-> { first.reload.position == 1 && second.reload.position == 0 })
    assert_equal [ second.id, first.id ], card_ids_in(columns(:todo))
  ensure
    page.driver.browser.execute_cdp("Emulation.setTouchEmulationEnabled", enabled: false)
  end

  test "an archived card opens from its column, newest first, with when it was archived, and is restored from there" do
    older = cards(:first_task)
    older.update!(archived_at: 3.days.ago)
    newer = cards(:second_task)
    newer.update!(title: "A long title that the column cuts off, but the dialog shows from its first word to its last", archived_at: 1.hour.ago, column: older.column)
    visit tool_board_path(@tool)
    wait_for_stimulus "board"

    within("#board-column-#{older.column_id}") do
      click_on "2 archived"
      rows = all("[data-archived-card]").map { |row| row["data-archived-card"].to_i }
      assert_equal [ newer.id, older.id ], rows
      find("[data-archived-card='#{newer.id}'] .board-card-archived-open").click
    end

    within("dialog.card-sheet[open]") do
      assert_selector "h2", text: newer.title
      assert_selector "[data-card-archived]", text: "Archived"
      click_on "Restore card"
    end

    assert_selector "[data-card-id='#{newer.id}']", text: newer.title
    assert_no_selector "dialog.card-sheet[open]"
    assert_no_selector "dialog.card-sheet[data-live-busy]"
    assert_not newer.reload.archived?
  end

  private

  # Saving the tool's settings comes back to the board with a notice
  def rename_board_to(name)
    visit tool_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "sidebar"
    find("[data-action~='click->sidebar#editTool'][data-tool-id='#{@tool.id}']", visible: :all).execute_script("this.click()")
    within("dialog#edit-tool-modal[open]") do
      fill_in "Name", with: name
      click_on "Save Changes"
    end
  end

  def centre_of(selector)
    evaluate_script(<<~JS).symbolize_keys
      (() => {
        const box = document.querySelector(#{selector.to_json}).getBoundingClientRect()
        return { x: Math.round(box.left + box.width / 2), y: Math.round(box.top + box.height / 2) }
      })()
    JS
  end

  def card_ids_in(column)
    evaluate_script("[...document.querySelectorAll('#column-#{column.id}-cards > [data-sort-id]')].map(card => Number(card.dataset.sortId))")
  end

  # A finger put down, moved in steps and lifted, the way a phone reports it
  def touch_drag(from, to, hold:)
    touch = ->(type, point = nil) do
      page.driver.browser.execute_cdp("Input.dispatchTouchEvent", type: type, touchPoints: point ? [ point ] : [])
    end
    steps = 8

    touch.call("touchStart", from)
    sleep hold
    (1..steps).each do |step|
      touch.call("touchMove", x: from[:x] + (to[:x] - from[:x]) * step / steps, y: from[:y] + (to[:y] - from[:y]) * step / steps)
      sleep 0.06
    end
    touch.call("touchEnd")
  end

  def open_card(card)
    wait_for_turbo
    wait_for_stimulus "board"
    find("[data-card-id='#{card.id}']").click
    # The card's details are fetched before the dialog opens
    assert_selector "dialog[open] [data-controller='board-card']", wait: 10
  end
end
