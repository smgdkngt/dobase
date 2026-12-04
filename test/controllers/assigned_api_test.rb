# frozen_string_literal: true

require "test_helper"

class AssignedApiTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
  end

  test "a read token lists assigned and due work grouped into overdue, today, next_7_days, and later" do
    today = Time.zone.today
    cards(:first_task).update!(due_date: today - 2, assigned_user: @user, color: "red")
    cards(:third_task).update!(due_date: today, assigned_user: @user)
    todo_items(:pending_one).update!(due_date: today + 2, assigned_user: @user, recurrence_rule: "weekly")
    cards(:second_task).update!(due_date: nil, assigned_user: @user)
    cards(:completed_task).update!(due_date: today - 3, assigned_user: @user)

    get assigned_path, headers: api_headers(@user, permission: "read")

    assert_response :success
    body = response.parsed_body
    assert_equal today.iso8601, body["today"]
    assert_nil body["due"]
    assert_nil body["kind"]
    assert_equal false, body["mine"]
    assert_equal({ "overdue" => 1, "today" => 1, "next_7_days" => 1, "later" => 1, "total" => 4 }, body["counts"])

    overdue = body.dig("groups", "overdue").first
    assert_equal "card", overdue["kind"]
    assert_equal cards(:first_task).id, overdue["id"]
    assert_equal "#{tools(:project_board).id}/#{cards(:first_task).id}", overdue["ref"]
    assert_equal "First task", overdue["title"]
    assert_equal (today - 2).iso8601, overdue["due_date"]
    assert_equal "overdue", overdue["group"]
    assert_equal tools(:project_board).id, overdue["tool_id"]
    assert_equal tools(:project_board).display_name, overdue["tool_name"]
    assert_equal columns(:todo).name, overdue["container"]
    assert_equal "red", overdue["color"]
    assert_equal @user.id, overdue.dig("assignee", "id")
    assert_match %r{\Ahttp://www\.example\.com/tools/\d+/board\?card=\d+\z}, overdue["url"]

    today_card = body.dig("groups", "today").first
    assert_equal cards(:third_task).id, today_card["id"]
    assert_equal "today", today_card["group"]

    week_todo = body.dig("groups", "next_7_days").first
    assert_equal "todo", week_todo["kind"]
    assert_equal todo_items(:pending_one).id, week_todo["id"]
    assert_equal "weekly", week_todo["recurrence_rule"]
    assert_match %r{\Ahttp://www\.example\.com/tools/\d+/todo\?item=\d+\z}, week_todo["url"]
  end

  test "supports due, kind, and mine query params" do
    today = Time.zone.today
    cards(:first_task).update!(due_date: today - 1, assigned_user: @user)
    cards(:second_task).update!(due_date: today + 2, assigned_user: nil)
    todo_items(:pending_one).update!(due_date: today + 3, assigned_user: @user)
    todo_items(:pending_two).update!(due_date: today + 20, assigned_user: @user)

    get assigned_path(due: "week", kind: "todo", mine: "true"), headers: api_headers(@user, permission: "read")

    assert_response :success
    body = response.parsed_body
    assert_equal "week", body["due"]
    assert_equal "todo", body["kind"]
    assert_equal true, body["mine"]
    assert_equal({ "overdue" => 0, "today" => 0, "next_7_days" => 1, "later" => 0, "total" => 1 }, body["counts"])
    assert_equal [ todo_items(:pending_one).title ], body.dig("groups", "next_7_days").pluck("title")
  end

  test "uses the token owner's profile time zone for today" do
    @user.update!(timezone: "Tokyo")

    travel_to Time.utc(2026, 12, 4, 16, 0, 0) do
      get assigned_path, headers: api_headers(@user, permission: "read")

      assert_response :success
      assert_equal "2026-12-05", response.parsed_body["today"]
    end
  end

  test "caps each group at 100 entries in JSON while keeping full totals in counts" do
    today = Time.zone.today
    102.times do |index|
      columns(:todo).cards.create!(title: "Overdue #{index}", due_date: today - 1, assigned_user: @user, position: index + 10)
    end

    get assigned_path, headers: api_headers(@user, permission: "read")

    assert_response :success
    body = response.parsed_body
    assert_equal 100, body.dig("groups", "overdue").size
    assert_equal 102, body.dig("counts", "overdue")
    assert_equal 102, body.dig("counts", "total")
  end

  test "without a token or session it answers 401" do
    get assigned_path, as: :json

    assert_response :unauthorized
  end
end

class AssignedControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as @user
  end

  test "shows grouped overdue, today, next 7 days, and later items with links to their tools" do
    today = Time.zone.today
    cards(:first_task).update!(due_date: today - 1, assigned_user: @user)
    cards(:third_task).update!(due_date: today, assigned_user: @user)
    todo_items(:pending_one).update!(due_date: today + 2, assigned_user: @user)
    cards(:second_task).update!(due_date: nil, assigned_user: @user)
    todo_items(:pending_two).update!(due_date: today - 3, assigned_user: nil)

    get assigned_path

    assert_response :success
    assert_select "h1", text: "My work"
    assert_select "[data-assigned-group='overdue'] a[href='#{tool_board_path(tools(:project_board), card: cards(:first_task).id)}']", text: /First task/
    assert_select "[data-assigned-group='today'] a[href='#{tool_board_path(tools(:project_board), card: cards(:third_task).id)}']", text: /Third task/
    assert_select "[data-assigned-group='next_7_days'] a[href='#{tool_todo_path(tools(:my_todos), item: todo_items(:pending_one).id)}']", text: /Buy groceries/
    assert_select "[data-assigned-group='later'] a[href='#{tool_board_path(tools(:project_board), card: cards(:second_task).id)}']", text: /Second task/
    assert_select "aside#sidebar a[href='#{assigned_path}'] .badge.badge-error.badge-sm[aria-label='1 overdue']", text: "1"
    assert_select "a.command-palette-item[href='#{assigned_path}']", text: /My work/
  end

  test "renders inside the assigned-work turbo frame for the workspace modal" do
    today = Time.zone.today
    cards(:first_task).update!(due_date: today - 1, assigned_user: @user)

    get assigned_path, headers: { "Turbo-Frame" => "assigned-work" }

    assert_response :success
    assert_select "turbo-frame#assigned-work"
    assert_select "h1", count: 0
    assert_select "turbo-frame#assigned-work a[data-turbo-frame='_top'][href='#{tool_board_path(tools(:project_board), card: cards(:first_task).id)}']", text: /First task/
  end

  test "shows empty state when nothing is due or assigned" do
    get assigned_path

    assert_response :success
    assert_select ".empty-state", text: /Nothing due or assigned/
  end

  test "filters in HTML by due, kind, and mine" do
    today = Time.zone.today
    cards(:first_task).update!(due_date: today - 1, assigned_user: @user)
    todo_items(:pending_one).update!(due_date: today + 2, assigned_user: nil)

    get assigned_path(mine: "true")

    assert_response :success
    assert_select "[data-assigned-group='overdue']", count: 1
    assert_select "[data-assigned-group='next_7_days']", count: 0
  end

  test "shows overflow note in HTML when a group exceeds the limit" do
    today = Time.zone.today
    102.times do |index|
      columns(:todo).cards.create!(title: "Overdue #{index}", due_date: today - 1, assigned_user: @user, position: index + 10)
    end

    get assigned_path

    assert_response :success
    assert_select "[data-assigned-group='overdue'] .badge", text: "102"
    assert_select "[data-assigned-group='overdue'] a[data-assigned-entry-kind='card']", count: 100
    assert_select "[data-assigned-group='overdue'] p", text: "and 2 more"
  end

  test "redirects unauthenticated HTML requests to login" do
    delete logout_path

    get assigned_path

    assert_redirected_to new_session_path
  end
end
