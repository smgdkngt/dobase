# frozen_string_literal: true

require "application_system_test_case"

# Pictures of the app, to lay a change beside what was there: `bin/screenshots`.
# Not a test (nothing here passes or fails on how a page looks), so `bin/rails test`
# leaves this file alone.
#
# Every scene is the example workspace the demo gives a visitor (Demo::Workspace), on
# a clock that stands still, in a window of a set size. Two runs of the same code
# give the same pictures to the pixel, so a pixel that differs is the change.
class ScreenshotScenes < ApplicationSystemTestCase
  # One scene after another. Above 50 tests Rails runs them in processes side by side, and
  # every scene starts a chromedriver of its own: processes that start one at the same
  # moment take the same port, and one of them finds nobody there
  parallelize(workers: 1)

  # A Wednesday, so tomorrow and yesterday are in the same week, and in the future,
  # so a cookie the server dates from here hasn't run out for the browser
  NOW = Time.utc(2030, 1, 16, 10, 0)
  WIDE = [ 1400, 900 ].freeze
  PHONE = [ 390, 844 ].freeze
  TABLET = [ 820, 1180 ].freeze
  SHOTS = Pathname.new(ENV.fetch("SHOTS", "tmp/shots/now")).expand_path(Rails.root)

  # A picture is taken once the page has come to rest: the same three times in a row,
  # half a second apart. What a page does a moment after it is there (a tool in sight
  # is said to be seen, and its dot goes) is in the picture that way.
  REST = 0.5
  SAME = 3
  TRIES = 30

  TILE = ".workspace-tile:not([hidden])"

  # What says a tool's page is all there, where `main` being there doesn't: a room
  # asks for the camera first, and headless Chrome has none
  THERE = { "Standup Room" => "[data-room-target='preJoinError']:not(.hidden)" }.freeze

  # A room's page waits until the tiles beside it are drawn. A room is a document of
  # its own, set at seven eighths, and the tiles are parts of the page, drawn at seven
  # eighths: the same size of letter by two ways, which the system's typeface spaces
  # a little differently, and a browser keeps the first of the two it meets for both
  # (see the teardown). Which page is first would be a matter of milliseconds.
  ROOMS = Concurrent::Event.new
  Tools::RoomsController.prepend(Module.new do
    def show
      ScreenshotScenes::ROOMS.wait(20)
      super
    end
  end)

  # Drawn by the processor, which draws the same thing the same way every time; the
  # graphics card rounds the edge of a letter one way now and another way then
  driven_by :selenium, using: :headless_chrome, screen_size: WIDE do |options|
    options.add_preference("profile.password_manager_leak_detection", false)
    options.add_argument("--disable-gpu")
    options.add_argument("--disable-gpu-rasterization")
    options.add_argument("--force-color-profile=srgb")
    options.add_argument("--disable-partial-raster")
    options.add_argument("--disable-skia-runtime-opts")
    options.add_argument("--run-all-compositor-stages-before-draw")
    options.add_argument("--disable-checker-imaging")
  end

  def self.scene(name, size: WIDE, scheme: "light", &block)
    test name do
      window(*size, scheme: scheme)
      instance_exec(&block)
      shoot name
    end
  end

  # The clock stops before the fixtures are read, which say "tomorrow" too
  def before_setup
    travel_to NOW
    super
  end

  setup do
    create_demo_tool_types
    @sophie = User.create!(first_name: "Sophie", last_name: "Chen", email_address: "sophie@moonshot-snacks.com", password: "password")
    Demo::Workspace.new(@sophie).build
    # A chat in sight reads its messages, and the count on the bell follows when the
    # page hears of it, which is sooner or later than the picture. So they are read.
    @sophie.notifications.joins(:event).where(noticed_events: { type: "ChatMessageNotifier" }).update_all(read_at: NOW, seen_at: NOW)
  end

  # Every scene in a browser of its own. A browser keeps, for as long as it runs, the
  # first shape it made of a typeface at a size, and a tile's letters (drawn at seven
  # eighths) and a room's (set at seven eighths) come to the same size by two ways
  # that give the system's typeface a slightly different spacing. Whichever a browser
  # met first is what it draws both with from then on, so in a browser that goes on
  # from scene to scene a heading sits a fraction of a pixel further by what the scenes
  # before it happened to be.
  teardown do
    page.driver.quit
  end

  # (a room's page is held back only by a scene with other tiles beside it: `workspace`)
  setup { ROOMS.set }

  # ── The workspace: a wide window ──

  %w[Product\ Launch Team\ Chat Launch\ Tasks Launch\ Docs Team\ Files Mail Calendar Standup\ Room].each do |tool|
    scene "workspace/#{tool.parameterize}" do
      workspace tool
    end
  end

  scene "workspace/team-chat-new" do
    chat = Chats::Chat.find_by!(tool: @sophie.owned_tools.find_by!(name: "Team Chat"))
    before = chat.messages.order(created_at: :desc).second
    chat.read_receipts.upsert({ user_id: @sophie.id, last_read_message_id: before.id, last_read_at: before.created_at }, unique_by: %i[chat_id user_id])
    workspace "Team Chat"
    assert_selector ".chat-unread-divider"
    find("##{ActionView::RecordIdentifier.dom_id(before)}").hover
  end

  scene "workspace/team-files-preview" do
    workspace "Team Files"
    find(".files-row", text: "launch-checklist.csv").click
    assert_selector ".files-pane .files-pane-title", text: "launch-checklist.csv"
  end

  scene "workspace/team-files-preview-dark", scheme: "dark" do
    workspace "Team Files"
    find(".files-row", text: "team-contacts.txt").click
    assert_selector ".files-pane .files-pane-title", text: "team-contacts.txt"
  end

  scene "workspace/team-files-two-tiles" do
    workspace "Team Files", "Launch Docs"
  end

  scene "workspace/mail-conversation-in-four-tiles" do
    workspace "Product Launch", "Team Chat", page_of("Mail", "mails/#{mail("Seed Round Follow-up").id}"), "Launch Tasks"
    assert_selector ".mail-detail-header"
  end

  scene "workspace/four-tiles" do
    workspace "Product Launch", "Team Chat", "Mail", "Launch Tasks"
  end

  [ 1024, 1240, 1440 ].each do |width|
    scene "workspace/bar-four-desktops-#{width}", size: [ width, 700 ] do
      @sophie.owned_tools.find_by!(name: "Snack Ideas").update!(name: "🛒 Snack Ideas")
      desktops({ "Work" => [ "Product Launch", "Team Chat" ],
                 "Privé" => [ "🛒 Snack Ideas", "Mail", "Recipes" ],
                 "Digire" => [ "Launch Docs", "Team Files", "Calendar" ],
                 "Clients" => [ "Dev Notes", "Personal Notes", "Launch Tasks", "Team Chat", "Mail" ] })
    end
  end

  [ "light", "dark" ].each do |scheme|
    scene "workspace/menu-with-news-#{scheme}", size: [ 1240, 700 ], scheme: scheme do
      Collaborator.where(user: @sophie, tool: @sophie.owned_tools.find_by!(name: "Team Chat")).update_all(last_seen_at: 1.week.ago)
      workspace "Mail"
    end
  end

  [ "light", "dark" ].each do |scheme|
    scene "phone/menu-with-news-#{scheme}", size: PHONE, scheme: scheme do
      Collaborator.where(user: @sophie, tool: @sophie.owned_tools.find_by!(name: "Team Chat")).update_all(last_seen_at: 1.week.ago)
      one_tool page_of("Mail")
    end
  end

  scene "workspace/four-more-tiles" do
    workspace "Calendar", "Team Files", "Launch Docs", "Standup Room"
  end

  scene "workspace/four-tiles-dark", scheme: "dark" do
    workspace "Product Launch", "Team Chat", "Mail", "Launch Tasks"
  end

  scene "workspace/four-tiles-themed" do
    @sophie.choose_theme("tokyo-night")
    @sophie.update!(typeface: "mono")
    workspace "Product Launch", "Team Chat", "Mail", "Launch Tasks"
  end

  # Someone's first time: nothing arranged yet, so the first tool, and a line about tiles
  scene "workspace/first-visit" do
    workspace first_visit: true
  end

  scene "workspace/menu" do
    workspace "Product Launch", "Team Chat"
    find(".workspace-bar-btn[aria-label='Menu']").click
    assert_selector ".sidebar.open"
  end

  scene "workspace/menu-dark", scheme: "dark" do
    workspace "Product Launch", "Team Chat"
    find(".workspace-bar-btn[aria-label='Menu']").click
    assert_selector ".sidebar.open"
  end

  scene "workspace/menu-recent-two-rows", size: [ 1240, 700 ] do
    { "Snack Ideas" => "Marktplaats", "Team Files" => "Bestanden Sem Goedknegt", "Dev Notes" => "Personal knowledge base",
      "Recipes" => "Recipes from grandma", "Calendar" => "Family calendar" }.each_with_index do |(name, new_name), index|
      tool = @sophie.owned_tools.find_by!(name: name)
      tool.update!(name: new_name)
      tool.collaborators.find_by!(user: @sophie).update_columns(last_seen_at: NOW - index.minutes)
    end
    workspace "Product Launch", "Team Chat"
    find(".workspace-bar-btn[aria-label='Menu']").click
    assert_selector ".sidebar.open .menu-recent-item", count: 5
  end

  scene "workspace/bar-six-desktops-1240", size: [ 1240, 700 ] do
    desktops({ "Work" => [ "Product Launch", "Team Chat" ], "Privé" => [ "Mail" ], "Digire" => [ "Launch Docs" ],
               "Home" => [ "Recipes" ], "Notes" => [ "Dev Notes" ], "Files" => [ "Team Files" ] })
  end

  scene "workspace/menu-searching" do
    workspace "Product Launch", "Team Chat"
    find(".workspace-bar-btn[aria-label='Menu']").click
    find(".sidebar.open input[data-command-palette-target='input']").set("la")
    assert_selector ".command-palette-item.selected"
  end

  scene "workspace/document" do
    workspace page_of("Launch Docs", "docs/documents/#{document("Brand Guidelines").id}")
  end

  scene "workspace/document-1100", size: [ 1100, 800 ] do
    workspace page_of("Launch Docs", "docs/documents/#{document("Brand Guidelines").id}")
  end

  scene "workspace/document-two-tiles" do
    workspace "Team Files", page_of("Launch Docs", "docs/documents/#{document("Brand Guidelines").id}")
  end

  scene "workspace/mail-conversation" do
    workspace page_of("Mail", "mails/#{mail("Seed Round Follow-up").id}")
  end

  scene "workspace/mail-conversation-notes" do
    thread = mail_thread_with_notes
    workspace page_of("Mail", "mails/#{thread.id}")
    assert_selector "#{TILE} .mail-thread .mail-note", count: 2
  end

  scene "workspace/mail-board" do
    workspace page_of("Mail", "mails/board")
    assert_selector "#{TILE} .mail-board-column", count: 5
  end

  scene "workspace/mail-board-open" do
    workspace page_of("Mail", "mails/board?open=#{mail("Seed Round Follow-up").id}")
    assert_selector "#{TILE} .mail-board-column", count: 5
    assert_selector "#{TILE} .mail-board-panel .mail-detail-header"
  end

  scene "workspace/file" do
    workspace page_of("Team Files", "files/items/#{file("launch-checklist.csv").id}")
  end

  scene "workspace/file-text" do
    workspace page_of("Team Files", "files/items/#{file("team-contacts.txt").id}")
  end

  # The reading pages in a dark system and in a theme
  { "-dark" => nil, "-themed" => "tokyo-night" }.each do |look, theme|
    scheme = theme ? "light" : "dark"

    scene "workspace/mail-conversation#{look}", scheme: scheme do
      @sophie.choose_theme(theme) if theme
      workspace page_of("Mail", "mails/#{mail("Seed Round Follow-up").id}")
    end

    scene "workspace/document#{look}", scheme: scheme do
      @sophie.choose_theme(theme) if theme
      workspace page_of("Launch Docs", "docs/documents/#{document("Brand Guidelines").id}")
    end

    scene "workspace/file#{look}", scheme: scheme do
      @sophie.choose_theme(theme) if theme
      workspace page_of("Team Files", "files/items/#{file("launch-checklist.csv").id}")
    end
  end

  # Mail the server took for junk, opened there: Not junk takes it to the inbox
  scene "workspace/mail-junk" do
    workspace page_of("Mail", "mails/#{mail("Tasting night at The Corner Pantry: you're invited").id}?folder=junk")
  end

  scene "workspace/card" do
    workspace page_of("Product Launch", "board?card=#{card("Write press release for launch day").id}")
    assert_selector "#{TILE} > .tile-frame dialog[open]"
  end

  scene "workspace/card-dark", scheme: "dark" do
    workspace page_of("Product Launch", "board?card=#{card("Write press release for launch day").id}")
    assert_selector "#{TILE} > .tile-frame dialog[open]"
  end

  scene "workspace/card-in-four-tiles" do
    workspace page_of("Product Launch", "board?card=#{card("Write press release for launch day").id}"), "Team Chat", "Mail", "Launch Tasks"
    assert_selector "#{TILE} > .tile-frame dialog[open]"
  end

  scene "workspace/todo" do
    workspace page_of("Launch Tasks", "todo?item=#{todo("Write launch email newsletter").id}")
    assert_selector "#{TILE} > .tile-frame dialog[open]"
  end

  scene "workspace/my-work" do
    workspace "Product Launch", "Launch Tasks"
    find(".workspace-bar-btn[aria-label='Menu']").click
    within ".sidebar.open" do
      click_on "My work"
    end
    assert_selector "dialog#assigned-modal[open] [data-assigned-group]"
  end

  # ── A card's colours: the same in the app's own look and in every theme ──

  { "" => nil, "-dark" => nil, "-lumon" => "lumon", "-rose-pine" => "rose-pine", "-matte-black" => "matte-black" }.each do |look, theme|
    scheme = look == "-dark" ? "dark" : "light"

    scene "colours/board#{look}", scheme: scheme do
      six_colours
      @sophie.choose_theme(theme) if theme
      workspace "Product Launch"
    end

    scene "colours/card#{look}", scheme: scheme do
      six_colours
      @sophie.choose_theme(theme) if theme
      workspace page_of("Product Launch", "board?card=#{card("Write press release for launch day").id}")
      assert_selector "#{TILE} > .tile-frame dialog[open]"
      find("button[data-card-prop='label']").click
      assert_selector ".card-prop-menu:popover-open"
    end
  end

  # ── One tool at a time: a phone ──

  %w[Product\ Launch Team\ Chat Launch\ Tasks Launch\ Docs Team\ Files Mail Calendar Standup\ Room].each do |tool|
    scene "phone/#{tool.parameterize}", size: PHONE do
      one_tool page_of(tool)
      assert_selector THERE.fetch(tool, "main")
    end
  end

  scene "phone/menu", size: PHONE do
    one_tool page_of("Product Launch")
    find(".mobile-bottom-bar-menu").click
    assert_selector ".sidebar.open"
  end

  scene "phone/search", size: PHONE do
    one_tool page_of("Product Launch")
    find(".mobile-bottom-bar-search").click
    assert_selector "dialog[open] input[data-command-palette-target='input']"
  end

  scene "phone/document", size: PHONE do
    one_tool page_of("Launch Docs", "docs/documents/#{document("Brand Guidelines").id}")
  end

  scene "phone/mail-conversation", size: PHONE do
    one_tool page_of("Mail", "mails/#{mail("Seed Round Follow-up").id}")
  end

  scene "phone/mail-conversation-notes", size: PHONE do
    thread = mail_thread_with_notes
    one_tool page_of("Mail", "mails/#{thread.id}")
    assert_selector ".mail-thread .mail-note", count: 2
  end

  scene "phone/mail-board", size: PHONE do
    one_tool page_of("Mail", "mails/board")
    assert_selector ".mail-board-tabs .mail-board-tab", count: 5
  end

  scene "phone/mail-board-open", size: PHONE do
    one_tool page_of("Mail", "mails/board?open=#{mail("Seed Round Follow-up").id}")
    assert_selector ".mail-board-panel .mail-detail-header"
  end

  scene "phone/file", size: PHONE do
    one_tool page_of("Team Files", "files/items/#{file("launch-checklist.csv").id}")
  end

  scene "phone/mail-conversation-dark", size: PHONE, scheme: "dark" do
    one_tool page_of("Mail", "mails/#{mail("Seed Round Follow-up").id}")
  end

  scene "phone/mail-junk", size: PHONE do
    one_tool page_of("Mail", "mails?folder=junk")
  end

  # Junk in the folders, beside the trash
  scene "workspace/mail-folders" do
    workspace page_of("Mail", "mails?folder=junk")
    find("#{TILE} .mail-folder-picker button").click
    assert_selector "#{TILE} .mail-folder-picker [popover]:popover-open"
  end

  scene "workspace/mail-selecting" do
    workspace "Mail"
    rows = all("#{TILE} .mail-list-item a.mail-list-link", minimum: 3)
    rows[0].click(:shift)
    rows[2].click(:shift)
    assert_selector "#{TILE} .mail-list-item[data-picked]", count: 3
  end

  scene "phone/mail-junk-open", size: PHONE do
    one_tool page_of("Mail", "mails/#{mail("Tasting night at The Corner Pantry: you're invited").id}?folder=junk")
  end

  scene "phone/mail-compose", size: PHONE do
    one_tool page_of("Mail", "mails/new")
  end

  # A reply with the mail it answers opened below the text
  scene "phone/mail-reply", size: PHONE do
    one_tool page_of("Mail", "mails/new?reply_to=#{mail("Seed Round Follow-up").id}")
    find(".compose-quote-toggle").click
    within_frame(find(".compose-quote iframe")) { assert_selector "body *" }
  end

  scene "phone/card", size: PHONE do
    one_tool page_of("Product Launch", "board?card=#{card("Write press release for launch day").id}")
    assert_selector "dialog[open]"
  end

  scene "phone/todo", size: PHONE do
    one_tool page_of("Launch Tasks", "todo?item=#{todo("Write launch email newsletter").id}")
    assert_selector "dialog[open]"
  end

  scene "phone/profile", size: PHONE do
    one_tool edit_profile_path
  end

  scene "phone/my-work", size: PHONE do
    one_tool assigned_path
  end

  scene "phone/product-launch-dark", size: PHONE, scheme: "dark" do
    one_tool page_of("Product Launch")
  end

  scene "phone/mail-themed", size: PHONE do
    @sophie.choose_theme("gruvbox")
    one_tool page_of("Mail")
  end

  # ── A tablet held upright: one tool at a time, the menu beside it ──

  %w[Product\ Launch Mail].each do |tool|
    scene "tablet/#{tool.parameterize}", size: TABLET do
      one_tool page_of(tool)
    end
  end

  scene "tablet/product-launch-dark", size: TABLET, scheme: "dark" do
    one_tool page_of("Product Launch")
  end

  scene "tablet-landscape/mail", size: [ 900, 800 ] do
    one_tool page_of("Mail")
  end

  # ── Nobody signed in ──

  scene "signed-out/sign-in" do
    visit new_session_path
    assert_selector "form"
  end

  scene "signed-out/sign-in-phone", size: PHONE do
    visit new_session_path
    assert_selector "form"
  end

  scene "signed-out/forgot-password" do
    visit new_password_path
    assert_selector "form"
  end

  # A link from another program, handed on to the installed app (headless Chrome has
  # none, so the page stays)
  scene "signed-out/open-in-the-app" do
    visit "/app#{page_of("Product Launch", "board")}"
    assert_selector "h1"
  end

  private

  # ── What a scene is made of ──

  # The workspace with these tools as its tiles (by name, or the path of a page):
  # one alone, two side by side, four in a square
  def workspace(*pages, first_visit: false)
    paths = pages.map { |page| page.start_with?("/") ? page : page_of(page) }
    there = pages.map { |page| THERE.fetch(page, "main") }
    ids = paths.each_index.map { |index| "tile#{index + 1}" }
    tree = case ids
    in [] then nil
    in [ one ] then { tile: one }
    in [ one, two ] then split("row", one, two)
    in [ one, two, three, four ] then split("row", split("column", one, three), split("column", two, four))
    end
    desk = { tree: tree, focus: ids.first, alone: false, name: "" }
    state = { desk: 1, desks: { "1" => desk }, tiles: ids.zip(paths).to_h { |id, path| [ id, { url: path, title: "" } ] } }
    @sophie.create_workspace_layout!(state: state, revision: 1) unless first_visit

    ROOMS.reset if pages.many?
    sign_in(told_about_tiles: !first_visit)
    assert_selector "[data-controller~='workspace']"
    wait_for_stimulus "workspace"
    count = first_visit ? 1 : ids.size
    assert_selector "#{TILE} > :is(iframe, .tile-frame)", count: count
    # A tile is a part of this page, or (a room) a document of its own. The parts of
    # the page first, and a room's page only once they are drawn (ROOMS)
    frames = all("#{TILE} > :is(iframe, .tile-frame)").first(count).each_with_index.partition { |frame, _| frame.tag_name != "iframe" }
    frames.first.each { |frame, _| within(frame) { assert_selector ".tile-page" } }
    ROOMS.set
    frames.last.each { |frame, index| within_frame(frame) { assert_selector there[index] || "main" } }
  end

  def desktops(named)
    tiles = {}
    desks = named.each_with_index.to_h do |(name, tools), index|
      ids = tools.each_index.map { |tile| "d#{index + 1}t#{tile + 1}" }
      ids.zip(tools) { |id, tool| tiles[id] = { url: page_of(tool), title: "" } }
      tree = ids.drop(1).reduce({ tile: ids.first }) { |tree, id| split("row", tree, id) }
      [ (index + 1).to_s, { tree: tree, focus: ids.first, alone: false, name: name } ]
    end
    @sophie.create_workspace_layout!(state: { desk: 1, desks: desks, tiles: tiles }, revision: 1)

    sign_in
    assert_selector "[data-controller~='workspace']"
    wait_for_stimulus "workspace"
    assert_selector "#{TILE} > .tile-frame .tile-page", count: named.values.first.size
    assert_selector ".workspace-desk", count: named.size
  end

  # A page with nothing around it but the bar at the bottom, as a narrow window has it
  def one_tool(path)
    sign_in
    visit path
    assert_selector "main"
  end

  def split(direction, first, second)
    leaf = ->(tree) { tree.is_a?(String) ? { tile: tree } : tree }
    { split: direction, ratio: 0.5, first: leaf.(first), second: leaf.(second) }
  end

  def page_of(tool_name, page = nil)
    tool = @sophie.owned_tools.find_by!(name: tool_name)
    page ? "/tools/#{tool.id}/#{page}" : tool_path(tool)
  end

  # Every colour a card can have, on the cards of the launch board
  def six_colours
    board = Boards::Board.find_by!(tool: @sophie.owned_tools.find_by!(name: "Product Launch"))
    board.columns.flat_map(&:cards).zip(BoardsHelper::CARD_COLORS.keys.cycle) { |card, color| card.update_columns(color: color) }
  end

  def card(title) = Boards::Card.find_by!(title: title)
  def todo(title) = Todos::Item.find_by!(title: title)
  def document(title) = Docs::Document.find_by!(title: title)
  def mail(subject) = Mails::Message.find_by!(subject: subject)
  def file(name) = Files::Item.find_by!(name: name)

  def mail_thread_with_notes
    first = mail("Seed Round Follow-up")
    first.update!(read: true)
    account = first.account
    account.notes.create!(
      thread_key: first.thread_key,
      user: @sophie,
      body: "Checked our Q1 numbers — valuation cap looks solid, looping Marcus in before replying.",
      status: "picked_up",
      created_at: 4.hours.ago - 30.minutes
    )
    account.notes.create!(
      thread_key: first.thread_key,
      user: @sophie,
      body: "Thursday 2:00 PM is free on the calendar; drafted talking points in Launch Docs.",
      status: "waiting_on_other",
      via: "Claude",
      agent: true,
      created_at: 3.hours.ago
    )
    account.messages.create!(
      message_id: "<011@moonshot-snacks.com>",
      thread_id: first.thread_id,
      uid: 11,
      folder: "INBOX",
      subject: "Re: Seed Round Follow-up",
      from_name: "Rachel Kim",
      from_address: "rachel@northstarvc.com",
      to_addresses: '["sophie@moonshot-snacks.com"]',
      in_reply_to: "<007@moonshot-snacks.com>",
      body_html: "<p>Perfect, see you Thursday at 2pm! I'll send a calendar invite shortly.</p><p>Rachel</p>",
      body_plain: "Perfect, see you Thursday at 2pm! I'll send a calendar invite shortly. Rachel",
      sent_at: 2.hours.ago,
      read: true
    )
  end

  # ── The browser ──

  # A window of exactly this size, in a light or a dark system, on the server's clock
  def window(width, height, scheme:)
    browser = page.driver.browser
    browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: false)
    browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-color-scheme", value: scheme } ])
    browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: "UTC")
    browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
      (() => {
        const ahead = #{(NOW.to_f * 1000).to_i} - Date.now()
        const Real = Date
        window.Date = class extends Real {
          constructor(...given) { given.length ? super(...given) : super(Real.now() + ahead) }
          static now() { return Real.now() + ahead }
        }
      })()
    JS
  end

  # As it is outside the tests: a wide window works in the workspace, a narrow one
  # has one tool at a time. Nothing a scene before this one left in the browser.
  def sign_in(told_about_tiles: true)
    visit new_session_path
    page.execute_script("localStorage.clear(); sessionStorage.clear()")
    page.execute_script("localStorage.setItem('dobase:workspace:hint', 'seen')") if told_about_tiles
    fill_in "Email", with: @sophie.email_address
    fill_in "Password", with: "password"
    click_on "Sign In"
    assert_no_current_path new_session_path, wait: 15
    page.driver.browser.action.move_to_location(0, 0).perform
  end

  # ── The picture ──

  def shoot(name)
    file = SHOTS.join("#{name}.png")
    file.dirname.mkpath

    pictures = []
    TRIES.times do
      hold_still
      sleep REST
      pictures << page.driver.browser.screenshot_as(:png)
      return file.binwrite(pictures.last) if pictures.size >= SAME && pictures.last(SAME).uniq.one?
    end

    file.binwrite(pictures.last)
    flunk "#{name} never came to rest: its picture kept changing"
  end

  # Whatever moves by itself is put where it ends up, in the page and in every frame
  # of it: animations and transitions are finished (one that never ends is stopped at
  # its start), and no caret blinks
  def hold_still
    page.execute_script(<<~JS)
      const pages = (frame) => {
        const found = [ frame ]
        for (const inner of frame.document.querySelectorAll("iframe")) {
          try { if (inner.contentDocument) found.push(...pages(inner.contentWindow)) } catch (error) {}
        }
        return found
      }

      for (const frame of pages(window)) {
        if (!frame.document.screenshotCalm) {
          const calm = new frame.CSSStyleSheet()
          calm.replaceSync("* { caret-color: transparent !important }")
          frame.document.adoptedStyleSheets = [ ...frame.document.adoptedStyleSheets, calm ]
          frame.document.screenshotCalm = true
        }
        for (const animation of frame.document.getAnimations()) {
          try { animation.finish() } catch (error) { animation.currentTime = 0; animation.pause() }
        }
      }
    JS
  end
end
