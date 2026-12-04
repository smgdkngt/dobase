# frozen_string_literal: true

require "test_helper"

class WorkspaceSearchTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  test "finds a card, and links to the board with the card open" do
    hit = search(users(:one), "First task").find { |h| h.kind == :card }

    assert_equal "First task", hit.title
    assert_equal "/tools/#{tools(:project_board).id}/board?card=#{cards(:first_task).id}", hit.path
  end

  test "finds a document by what's written in it, with the words around the match" do
    docs_documents(:meeting_notes).update!(content: "<p>We agreed to ship the gamma release on Friday after lunch.</p>")

    hit = search(users(:one), "gamma release").find { |h| h.kind == :document }

    assert_equal "Meeting Notes", hit.title
    assert_includes hit.excerpt, "gamma release"
  end

  test "never finds anything in a tool you aren't on" do
    outsider = User.create!(first_name: "Out", last_name: "Sider", email_address: "outsider-search@example.com", password: "password123")

    assert_empty search(outsider, "First task")
    assert_empty search(outsider, "Meeting")
  end

  test "a colleague finds what's in a tool shared with them" do
    column = boards(:shared).columns.create!(name: "Doing", position: 0)
    column.cards.create!(title: "Quarterly zebra review", position: 0)

    assert_equal [ "Quarterly zebra review" ], search(users(:two), "zebra").map(&:title)
  end

  test "a percent sign is looked for, not treated as a wildcard" do
    assert_empty search(users(:one), "%%")
  end

  test "an underscore is looked for, not treated as any character" do
    tool = tools(:my_files)
    Files::Item.create!(tool: tool, name: "IMG_1234.jpg")
    Files::Item.create!(tool: tool, name: "IMGX1234.jpg")
    Files::Folder.create!(tool: tool, name: "raw_scans")

    assert_equal [ "IMG_1234.jpg" ], search(users(:one), "IMG_1234").map(&:title)
    assert_equal [ "raw_scans" ], search(users(:one), "raw_scans").map(&:title)
  end

  test "a percent sign in the middle of a search finds itself" do
    column = boards(:shared).columns.create!(name: "Doing", position: 0)
    column.cards.create!(title: "Budget is 50% spent", position: 0)
    column.cards.create!(title: "Budget is 500 spent", position: 1)
    todo_lists(:main).items.create!(title: "Ask for 50% off", position: 9)

    assert_equal [ "Budget is 50% spent", "Ask for 50% off" ], search(users(:one), "50%").map(&:title)
  end

  test "an underscore finds a chat message and a document that have one" do
    docs_documents(:meeting_notes).update!(content: "<p>Set APP_HOST before deploying.</p>")
    chat_type = ToolType.find_by(slug: "chat") || ToolType.create!(slug: "chat", name: "Chat", icon: "message-circle")
    chat = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: users(:one)).chat
    chat.messages.create!(user: users(:one), body: "<p>APP_HOST is wrong on staging</p>")
    chat.messages.create!(user: users(:one), body: "<p>APPXHOST is something else</p>")

    hits = search(users(:one), "APP_HOST")

    assert_equal %i[document message], hits.map(&:kind)
    assert_includes hits.last.excerpt, "APP_HOST is wrong"
  end

  test "one letter isn't enough to search on" do
    assert_not WorkspaceSearch.new(users(:one), "a").searchable?
    assert_empty search(users(:one), "a")
  end

  test "an archived card is found, marked archived and dated when it was archived" do
    cards(:first_task).update!(archived_at: 2.days.ago)

    hit = search(users(:one), "First task").find { |h| h.kind == :card }

    assert hit.archived
    assert_equal 2.days.ago.to_date, hit.date.to_date
    assert_equal "/tools/#{tools(:project_board).id}/board?card=#{cards(:first_task).id}", hit.path
  end

  test "open cards come before archived ones" do
    column = columns(:todo)
    column.cards.create!(title: "Walrus archived", position: 5, archived_at: 1.day.ago)
    column.cards.create!(title: "Walrus open", position: 6)

    assert_equal [ "Walrus open", "Walrus archived" ], search(users(:one), "walrus").map(&:title)
  end

  test "every word is looked for, in any order" do
    columns(:todo).cards.create!(title: "Bake cookie dough", position: 5)

    assert_equal [ "Bake cookie dough" ], search(users(:one), "dough cookie").map(&:title)
    assert_empty search(users(:one), "dough biscuit")
  end

  test "the words may be in different parts of a card: title, description, column" do
    columns(:in_progress).cards.create!(title: "Ferret food", description: "<p>Order from the <strong>pet shop</strong> downtown</p>", position: 5)

    hit = search(users(:one), "ferret downtown").sole

    assert_equal "Ferret food", hit.title
    assert_includes hit.excerpt, "downtown"
    assert_equal [ "Ferret food" ], search(users(:one), "ferret progress").map(&:title)
    assert_empty search(users(:one), "ferret strong"), "a word only in the HTML isn't a match"
  end

  test "a card is found by what its comments say" do
    card = columns(:todo).cards.create!(title: "Quarterly numbers", position: 5)
    card.comments.create!(user: users(:one), body: "<p>The okapi figures are in</p>")

    hit = search(users(:one), "okapi").sole

    assert_equal "Quarterly numbers", hit.title
    assert_includes hit.excerpt, "okapi figures"
  end

  test "a todo is found by its list's name, its description and its comments" do
    list = todo_lists(:main)
    list.update!(title: "Groceries")
    item = list.items.create!(title: "Basil", description: "<p>The <em>genovese</em> kind</p>", position: 9)
    item.comments.create!(user: users(:one), body: "<p>From the narwhal market</p>")

    assert_includes search(users(:one), "groceries basil").map(&:title), "Basil"
    assert_equal [ "Basil" ], search(users(:one), "genovese").map(&:title)
    assert_equal [ "Basil" ], search(users(:one), "narwhal").map(&:title)
  end

  test "mail is found by what it says, not only its subject" do
    hit = search(users(:one), "summary weekly").find { |h| h.kind == :mail }

    assert_equal "Your weekly report", hit.title
    assert_includes hit.excerpt, "summary"
    assert hit.date
  end

  test "a few of each kind are shown, and how many there are" do
    column = columns(:todo)
    7.times { |i| column.cards.create!(title: "Lemur #{i}", position: 10 + i) }

    search = WorkspaceSearch.new(users(:one), "lemur")

    assert_equal WorkspaceSearch::PER_KIND, search.hits.size
    assert_equal({ card: 7 }, search.totals)
    assert search.more?(:card)

    all = WorkspaceSearch.new(users(:one), "lemur", kind: "card")
    assert_equal 7, all.hits.size
    assert_not all.more?(:card)
  end

  test "a word with a capital outside A to Z finds it written either way" do
    column = columns(:todo)
    column.cards.create!(title: "Über the hill", position: 20)
    column.cards.create!(title: "über alles", position: 21)

    titles = search(users(:one), "Über").select { |hit| hit.kind == :card }.map(&:title)
    assert_equal [ "Über the hill", "über alles" ].sort, titles.sort
  end

  test "a query of hundreds of words is cut to a few, and still answers" do
    query = Array.new(1500) { |i| "w#{i}" }.join(" ")
    search = WorkspaceSearch.new(users(:one), query)

    assert_operator search.words.size, :<=, WorkspaceSearch::MOST_WORDS
    assert_equal [], search.hits
    assert_equal({}, search.totals)
  end

  test "mail is shown without reading its whole text" do
    mail = mails_messages(:inbox_unread)
    mail.update!(body_plain: "Kestrel #{"x " * 5000}")
    hit = search(users(:one), "kestrel").find { |found| found.kind == :mail }

    assert_equal mail.subject, hit.title
    assert_match(/Kestrel/, hit.excerpt)
  end

  test "every result has a date" do
    assert search(users(:one), "First task").all?(&:date)
  end

  test "open todos come before finished ones" do
    list = tools(:my_todos).todo_lists.first
    list.items.create!(title: "Zeta finished", position: 0, completed_at: Time.current)
    list.items.create!(title: "Zeta open", position: 1)

    todos = search(users(:one), "Zeta").select { |hit| hit.kind == :todo }.map(&:title)

    assert_equal [ "Zeta open", "Zeta finished" ], todos
  end

  test "a word that only appears inside the HTML of a text doesn't count as a match" do
    docs_documents(:meeting_notes).update!(content: %(<p>See <a href="https://example.com">the plan</a>.</p>))

    assert_not search(users(:one), "href").any? { |hit| hit.kind == :document }
    assert search(users(:one), "the plan").any? { |hit| hit.kind == :document }
  end

  test "finds files by transcript text with folder path and excerpt, and reports more past five" do
    tool = tools(:my_files)
    acme = tool.file_folders.create!(name: "Acme")
    perform_enqueued_jobs do
      tool.file_items.create!(name: "overleg.md", folder: acme,
        file: { io: StringIO.new("Notes about the capybara contract renewal."), filename: "overleg.md", content_type: "text/markdown" })
    end

    hit = search(users(:one), "capybara").find { |found| found.kind == :file }
    assert_equal "overleg.md", hit.title
    assert_includes hit.excerpt, "Acme"
    assert_includes hit.excerpt, "capybara"

    7.times do |i|
      client = tool.file_folders.create!(name: "Client #{i}")
      tool.file_items.create!(name: "standup-quokka.md", folder: client)
    end

    ws = WorkspaceSearch.new(users(:one), "quokka")
    assert_equal WorkspaceSearch::PER_KIND, ws.hits.count { |h| h.kind == :file }
    assert_equal 7, ws.totals[:file]
    assert ws.more?(:file)
    assert ws.hits.select { |h| h.kind == :file }.all? { |h| h.excerpt.start_with?("Client ") }

    all = WorkspaceSearch.new(users(:one), "quokka", kind: "file")
    assert_equal 7, all.hits.size
    assert_not all.more?(:file)
  end

  private

  def search(user, query)
    WorkspaceSearch.new(user, query).hits
  end
end
