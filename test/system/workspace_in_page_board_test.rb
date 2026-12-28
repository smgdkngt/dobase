# frozen_string_literal: true

require "application_system_test_case"

# A board as a tile in the workspace's own page (workspace_controller.js#inThisPage).
# What every such tile does is in workspace_in_page_test.rb; this is what a board has
# of its own.
class WorkspaceInPageBoardTest < ApplicationSystemTestCase
  TILE = ".workspace-tile:not([hidden], [data-leaving])"
  BOARD = "#{TILE} > turbo-frame.tile-frame"

  setup do
    @board = tools(:project_board)
    @room = tools(:my_room)
    sign_in_as users(:one)
    page.driver.browser.manage.delete_cookie("workspace")
    visit workspace_path(open: tool_path(@board))
    wait_for_stimulus "workspace"
    assert_selector "#{BOARD} .tile-page h1", text: @board.name
  end

  test "the board is part of the workspace's page, with its columns and cards" do
    within(BOARD) do
      assert_text "To Do"
      assert_text cards(:first_task).title
      assert_no_selector ".sidebar", visible: :all
    end
    assert_equal 0, page.evaluate_script("window.frames.length")
  end

  test "a card is added by its key, to the column you are in" do
    find(BOARD).click
    find("#{BOARD} .tile-page").send_keys("c")
    within(BOARD) do
      find("textarea[aria-label='Card title']:focus").send_keys("Ship it", :enter)
      assert_selector "#column-#{columns(:todo).id}-cards .board-card", text: "Ship it"
    end
    assert Boards::Card.exists?(title: "Ship it", column: columns(:todo))
    assert_current_path workspace_path

    # The field is open again in the same column, for the next card
    assert_selector "#{BOARD} #board-column-#{columns(:todo).id} textarea[aria-label='Card title']:focus"

    # The form went with the page that was drawn again: the keyboard is still the board's
    4.times do
      page.send_keys(:arrow_down)
      assert in_the_board?, "The keyboard went to #{where_the_keyboard_is}"
    end
  end

  test "a card's details open in a sheet inside its tile, and closing leaves the board as it was" do
    card = cards(:first_task)
    open_beside @room

    within(BOARD) { find("[data-card-id='#{card.id}']").click }

    assert_selector "#{BOARD} dialog.card-sheet[open]", text: card.title
    sheet = page.evaluate_script("document.querySelector('dialog.card-sheet').getBoundingClientRect().toJSON()")
    tile = page.evaluate_script("document.querySelector(#{BOARD.to_json}).getBoundingClientRect().toJSON()")
    assert_operator sheet["left"], :>=, tile["left"] - 1, "The sheet stays inside its tile"
    assert_operator sheet["right"], :<=, tile["right"] + 1, "The sheet stays inside its tile"
    assert_equal false, page.evaluate_script("document.querySelector('dialog.card-sheet').matches(':modal')")

    find("dialog.card-sheet [aria-label='Close']").click
    assert_no_selector "dialog.card-sheet[open]"
    assert_selector "#{BOARD}:not([src*='card='])"
    assert_selector "#{BOARD} [data-card-id='#{card.id}']"
  end

  test "a half-written comment on a card is there again when it opens again in the tile, and the newest comments show" do
    card = cards(:first_task)
    8.times { |n| card.comments.create!(user: users(:one), body: "Tile remark #{n + 1}", created_at: (10 - n).days.ago) }

    within(BOARD) { find("[data-card-id='#{card.id}']").click }
    within("dialog.card-sheet[open]") do
      assert_text "Tile remark 8"
      assert_no_text "Tile remark 3"
      assert_selector "summary", text: "Show 3 earlier"
      editable = find("form[action$='/comments'] .ProseMirror")
      editable.click
      editable.send_keys("Waiting on review")
    end
    # Closing draws the board again: the card is opened once that is done
    page.execute_script("window.boardDrawn = false; document.querySelector(arguments[0]).addEventListener('turbo:frame-load', () => { window.boardDrawn = true }, { once: true })", BOARD)
    find("dialog.card-sheet [aria-label='Close']").click
    assert_no_selector "dialog.card-sheet[open]"
    page.document.synchronize(10) { raise Capybara::ExpectationNotMet, "The board wasn't drawn again" unless page.evaluate_script("window.boardDrawn") }

    within(BOARD) { find("[data-card-id='#{card.id}']").click }
    assert_selector "dialog.card-sheet[open] form[action$='/comments'] .ProseMirror", text: "Waiting on review"
  end

  test "a card is dragged to another column" do
    card = cards(:first_task)
    dragged = find("#{BOARD} [data-card-id='#{card.id}']").native
    onto = find("#{BOARD} [data-card-id='#{cards(:third_task).id}']").native

    page.driver.browser.action.click_and_hold(dragged).move_by(10, 5).move_by(20, 5).move_to(onto, 0, 10).move_by(0, 5).release.perform

    assert_db_change(-> { card.reload.column_id == cards(:third_task).column_id })
    assert_no_selector "dialog[open]"
    assert_current_path workspace_path
  end

  test "a card is archived from its details, and is gone from the board" do
    card = cards(:second_task)
    within(BOARD) { find("[data-card-id='#{card.id}']").click }
    within("dialog.card-sheet[open]") { find("button[aria-label='More actions for #{card.title}']").click }
    find(".context-menu [role=menuitem]", text: "Archive card").click

    assert_no_selector "#{BOARD} #column-#{card.column_id}-cards > [data-card-id='#{card.id}']"
    assert_selector "#{BOARD} .tile-page h1", text: @board.name
    assert card.reload.archived?
    assert_no_selector "dialog.card-sheet[open]"
    assert_no_selector "dialog.card-sheet[data-live-busy], dialog.card-sheet[data-docked], dialog.card-sheet[data-open-card]"
    assert_current_path workspace_path
    assert_selector BOARD, count: 1
  end

  test "an archived card opens from its column in the tile" do
    card = cards(:second_task)
    card.update!(archived_at: 1.day.ago)
    visit workspace_path(open: tool_path(@board))
    wait_for_stimulus "workspace"

    within(BOARD) do
      click_on "1 archived"
      find("[data-archived-card='#{card.id}'] .board-card-archived-open").click
    end

    within("dialog.card-sheet[open]") do
      assert_selector "h2", text: card.title
      assert_selector "[data-card-archived]", text: "Archived"
      assert_link "Restore card"
    end
    assert_current_path workspace_path
  end

  test "a column is added by its key, collapsed and opened again" do
    find(BOARD).click
    find("#{BOARD} .tile-page").send_keys("n")
    within "dialog#add-column-modal-#{@board.id}[open]" do
      fill_in "Column name", with: "Later"
      click_on "Add Column"
    end
    assert_selector "#{BOARD} .board-column", text: "Later"
    assert_no_selector "dialog[open]"
    assert_current_path workspace_path

    todo = columns(:todo)
    within(BOARD) { find("[aria-label='Collapse #{todo.name} column']").click }
    assert_selector "#{BOARD} #board-column-#{todo.id}.collapsed"
    within(BOARD) { find("[aria-label='Expand #{todo.name} column']").click }
    assert_no_selector "#{BOARD} #board-column-#{todo.id}.collapsed"
  end

  test "a link to a card opens it in the tile that is there" do
    card = cards(:third_task)

    page.execute_script("Turbo.visit(arguments[0])", tool_board_path(@board, card: card.id))

    assert_selector "dialog.card-sheet[open]", text: card.title
    assert_selector BOARD, count: 1
    assert_current_path workspace_path
  end

  test "the filter by assignee is the board's own beside a todo list, and stays in the tile" do
    open_beside tools(:my_todos)
    assert_selector "#{TILE} > turbo-frame.tile-frame", count: 2

    board = find("#{BOARD}#tile-#{tile_id_of(@board)}")
    within(board) { click_on "All assignees" }
    within("#assignee-filter-menu-#{@board.id}:popover-open") { click_on "Unassigned" }

    assert_selector "#{BOARD}[src*='assignee=unassigned']"
    within(board) { assert_selector "h1", text: @board.name }
    assert_current_path workspace_path
  end

  test "reordering and back stay in the tile" do
    within(BOARD) { find("button[aria-label^='More actions for']").click }
    within(BOARD) { find(".context-menu [role=menuitem]", text: "Reorder").click }
    assert_selector "#{BOARD} .reorder-mode"

    within(BOARD) { click_on "Done" }
    assert_no_selector "#{BOARD} .reorder-mode"
    assert_current_path workspace_path
  end

  test "the arrows go from card to card and column to column, and never out of the board" do
    open_beside @room
    find(BOARD).click
    find("#{BOARD} .tile-page").send_keys(:arrow_down)

    seen = %i[arrow_right arrow_down arrow_left arrow_up].flat_map do |arrow|
      8.times.map do
        page.send_keys(arrow)
        assert in_the_board?, "#{arrow} took the keyboard out of the board, to #{where_the_keyboard_is}"
        page.evaluate_script("document.activeElement.closest('[data-card-id]')?.dataset.cardId")
      end
    end
    assert_operator seen.compact.uniq.size, :>=, 3, "The arrows only reached #{seen.compact.uniq}"
  end

  test "a card moved with Shift and the arrows stays on its own board, beside another board" do
    other = tools(:shared_board)
    %w[Backlog Doing].each_with_index { |name, i| boards(:shared).columns.create!(name: name, position: i) }
    open_beside other
    assert_selector "#{BOARD} .tile-page h1", text: other.name

    card = cards(:completed_task)
    left = find("#{BOARD}#tile-#{tile_id_of(@board)}")
    within(left) { find("#board-card-#{card.id}") }
    page.execute_script("document.querySelector(arguments[0]).focus()", "##{left[:id]} #board-card-#{card.id}")
    page.send_keys([ :shift, :arrow_right ])

    # Done is the last column of its board: there is nowhere to go to the right
    sleep 0.5
    assert_selector "##{left[:id]} #column-#{columns(:done).id}-cards #board-card-#{card.id}"
    assert_equal columns(:done).id, card.reload.column_id

    page.send_keys([ :shift, :arrow_left ])
    assert_selector "##{left[:id]} #column-#{columns(:in_progress).id}-cards #board-card-#{card.id}"
    assert_db_change -> { card.reload.column_id == columns(:in_progress).id }
  end

  # Dropped on another board, a card makes a card there that links back (drag_drop_controller.js).
  # The card itself stays where it was: it is never moved there as if it were that board's.
  test "a card dragged with the mouse onto another board stays on its own" do
    other = tools(:shared_board)
    backlog = boards(:shared).columns.create!(name: "Backlog", position: 0)
    open_beside other
    assert_selector "#{BOARD} .tile-page h1", text: other.name

    card = cards(:completed_task)
    left = "#tile-#{tile_id_of(@board)}"
    dragged = find("#{left} #board-card-#{card.id}").native
    onto = find("#tile-#{tile_id_of(other)} #column-#{backlog.id}-cards").native
    # The other board draws itself again once the server refused the card: watch whether
    # it was ever taken in, not only where it ends up
    page.execute_script(<<~JS, "#column-#{backlog.id}-cards", card.id.to_s)
      const [list, id] = [document.querySelector(arguments[0]), arguments[1]]
      window.takenIn = false
      new MutationObserver(() => { if (list.querySelector(`[data-card-id='${id}']`)) window.takenIn = true })
        .observe(list, { childList: true, subtree: true })
    JS
    page.driver.browser.action.click_and_hold(dragged).move_by(10, 5).move_by(20, 5)
      .move_to(onto, 0, -200).move_by(0, 10).move_by(0, 10).move_by(0, 10).release.perform

    assert_selector "#column-#{backlog.id}-cards .board-card", text: card.title
    assert_not page.evaluate_script("window.takenIn"), "The card itself was moved to the other board"
    assert_selector "#{left} #column-#{columns(:done).id}-cards #board-card-#{card.id}"
    assert_equal columns(:done).id, card.reload.column_id
  end

  private

  test "a card open in the board leaves the tile beside it as it was: its Escape and its live changes" do
    todos = tools(:my_todos)
    card = cards(:first_task)
    open_beside todos
    board = "#tile-#{tile_id_of(@board)}"
    other = "#tile-#{tile_id_of(todos)}"

    within(board) { find("[data-card-id='#{card.id}']").click }
    assert_selector "#{board} dialog.card-sheet[open]", text: card.title

    find(other).click
    find("#{other} .tile-page").send_keys(:arrow_down)
    assert page.evaluate_script("Boolean(document.activeElement.closest(#{other.to_json}) && document.activeElement.closest('[data-item-id]'))"), "The arrows didn't reach a todo"
    page.send_keys(:escape)
    page.send_keys(:escape)
    assert_selector "#{TILE}:focus > #{other}"
    assert_selector "#{board} dialog.card-sheet[open]", text: card.title

    token = users(:one).access_tokens.create!(name: "Terminal", permission: "write").token
    uri = URI.join(page.server_url, todo_list_items_path(todo_lists(:main)))
    request = Net::HTTP::Post.new(uri, "Authorization" => "Bearer #{token}", "Accept" => "application/json", "Content-Type" => "application/json")
    request.body = { item: { title: "Beside an open card" } }.to_json
    assert_operator Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }.code.to_i, :<, 300

    assert_selector "#{other} [data-item-id]", text: "Beside an open card"
    assert_selector "#{board} dialog.card-sheet[open]", text: card.title
  end

  test "a card stays open while a card is added in a column beside it" do
    card = cards(:first_task)
    within(BOARD) { find("[data-card-id='#{card.id}']").click }
    assert_selector "#{BOARD} dialog.card-sheet[open]", text: card.title

    within("#{BOARD} #board-column-#{columns(:done).id}") do
      click_on "Add card"
      find("textarea[name='card[title]']").send_keys("Added beside", :enter)
    end
    assert_selector "#{BOARD} #board-column-#{columns(:done).id} .board-card", text: "Added beside"
    assert_selector "#{BOARD} dialog.card-sheet[open]", text: card.title
  end

  test "a card open while its tile loads itself again keeps working, and closed it holds nothing up" do
    card = cards(:first_task)
    within(BOARD) { find("[data-card-id='#{card.id}']").click }
    assert_selector "#{BOARD} dialog.card-sheet[open]", text: card.title

    page.execute_script("document.querySelector(arguments[0]).reload()", BOARD)
    assert_selector "#{BOARD} dialog.card-sheet[open]", text: card.title
    find("#{BOARD} dialog.card-sheet[open] [aria-label='Close']").click
    assert_no_selector "dialog.card-sheet[open]"
    assert_no_selector "dialog.card-sheet[data-live-busy]"
    wait_until_listening "#{BOARD} .tile-page"

    token = users(:one).access_tokens.create!(name: "Terminal", permission: "write").token
    uri = URI.join(page.server_url, column_cards_path(columns(:done)))
    request = Net::HTTP::Post.new(uri, "Authorization" => "Bearer #{token}", "Accept" => "application/json", "Content-Type" => "application/json")
    request.body = { card: { title: "After the reload" } }.to_json
    assert_operator Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }.code.to_i, :<, 300
    assert_selector "#{BOARD} .board-card", text: "After the reload"
  end

  test "a card open in each of two boards: a change in one is drawn in that one's sheet" do
    other = tools(:shared_board)
    theirs = boards(:shared).columns.create!(name: "Backlog", position: 0).cards.create!(title: "Their card", position: 0)
    open_beside other
    mine = "#tile-#{tile_id_of(@board)}"
    beside = "#tile-#{tile_id_of(other)}"
    card = cards(:first_task)

    within(mine) { find("[data-card-id='#{card.id}']").click }
    assert_selector "#{mine} dialog.card-sheet[open]", text: card.title
    within(beside) { find("[data-card-id='#{theirs.id}']").click }
    assert_selector "#{beside} dialog.card-sheet[open]", text: theirs.title

    find("#{beside} dialog.card-sheet[open] button[data-card-prop='label']").click
    find(".card-prop-menu:popover-open [role=menuitem]", text: "Green").click

    assert_selector "#{beside} dialog.card-sheet[open] button[data-card-prop='label']", text: "Green"
    assert_selector "#{mine} dialog.card-sheet[open] h2", text: card.title
    assert_equal "green", theirs.reload.color
  end

  test "the same board in a second tile listens too" do
    wait_until_listening "#{BOARD} .tile-page"
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0], fresh: true } }))", tool_path(@board))
    assert_selector "#{TILE} > turbo-frame.tile-frame .tile-page h1", text: @board.name, count: 2

    second = page.evaluate_script("'#' + document.querySelectorAll('turbo-frame.tile-frame')[1].id")
    wait_until_listening "#{second} .tile-page"
  end

  test "the same board in two tiles: a change in the second tile's sheet is drawn in that sheet only" do
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0], fresh: true } }))", tool_path(@board))
    assert_selector "#{TILE} > turbo-frame.tile-frame .tile-page h1", text: @board.name, count: 2
    first, second = page.evaluate_script("[...document.querySelectorAll('turbo-frame.tile-frame')].map((frame) => '#' + frame.id)")
    mine = cards(:first_task)
    theirs = cards(:second_task)

    within(first) { find("[data-card-id='#{mine.id}']").click }
    assert_selector "#{first} dialog.card-sheet[open] h2", text: mine.title
    within(second) { find("[data-card-id='#{theirs.id}']").click }
    assert_selector "#{second} dialog.card-sheet[open] h2", text: theirs.title

    dialogs = page.evaluate_script("[...document.querySelectorAll('dialog.card-sheet')].map((sheet) => sheet.id)")
    assert_equal dialogs.uniq, dialogs, "Each tile's sheet has an id of its own"

    find("#{second} dialog.card-sheet[open] button[data-card-prop='label']").click
    find("#{second} .card-prop-menu:popover-open [role=menuitem]", text: "Green").click

    assert_selector "#{second} dialog.card-sheet[open] button[data-card-prop='label']", text: "Green"
    assert_selector "#{second} dialog.card-sheet[open] h2", text: theirs.title
    assert_selector "#{first} dialog.card-sheet[open] h2", text: mine.title
    assert_no_selector "#{first} dialog.card-sheet[open] button[data-card-prop='label']", text: "Green"
    assert_equal "green", theirs.reload.color
  end

  test "a tile opened at an archived card keeps its sheet open while the card loads" do
    card = cards(:second_task)
    card.update!(archived_at: 1.day.ago)

    page.execute_script("Turbo.visit(arguments[0])", tool_board_path(@board, card: card.id))

    assert_selector "#{BOARD} dialog.card-sheet[open] [data-card-archived]", text: "Archived"
    assert_no_selector "#{BOARD}[busy], #{BOARD}[aria-busy]"
    assert_selector "#{BOARD} dialog.card-sheet[open] h2", text: card.title
  end

  def open_beside(tool)
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0] } }))", tool_path(tool))
    assert_selector "#{TILE} > :is(iframe, turbo-frame)", count: 2
  end

  # The tile a tool is in, by the address of its frame
  def tile_id_of(tool)
    page.evaluate_script("document.querySelector(\"turbo-frame.tile-frame[src^='/tools/#{tool.id}'], turbo-frame.tile-frame[src*='/tools/#{tool.id}/']\").id.replace('tile-', '')")
  end

  def in_the_board?
    page.evaluate_script("Boolean(document.activeElement.closest('turbo-frame.tile-frame'))")
  end

  def where_the_keyboard_is
    page.evaluate_script("(document.activeElement.getAttribute('aria-label') || document.activeElement.className || document.activeElement.tagName).toString().slice(0, 80)")
  end
end
