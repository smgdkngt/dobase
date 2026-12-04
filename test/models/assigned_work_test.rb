# frozen_string_literal: true

require "test_helper"

class AssignedWorkTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @today = Date.new(2026, 12, 4)
  end

  test "groups open cards and todos into overdue, today, next 7 days, and later" do
    overdue_card = cards(:first_task)
    overdue_card.update!(due_date: @today - 2, assigned_user: @user)

    today_todo = todo_items(:pending_one)
    today_todo.update!(due_date: @today, assigned_user: @user)

    week_card = cards(:second_task)
    week_card.update!(due_date: @today + 7)

    later_todo = todo_items(:pending_two)
    later_todo.update!(due_date: @today + 8)

    undated_card = cards(:third_task)
    undated_card.update!(assigned_user: @user, due_date: nil)

    work = AssignedWork.new(@user, today: @today)

    assert_equal [ overdue_card.title ], work.grouped[:overdue].map(&:title)
    assert_equal [ today_todo.title ], work.grouped[:today].map(&:title)
    assert_equal [ week_card.title ], work.grouped[:next_7_days].map(&:title)
    assert_equal [ later_todo.title, undated_card.title ], work.grouped[:later].map(&:title)
    assert_equal({ overdue: 1, today: 1, next_7_days: 1, later: 2, total: 5 }, work.counts)
  end

  test "excludes archived cards, last-column cards, completed todos, deleted tools, and inaccessible tools" do
    cards(:first_task).update!(due_date: @today - 1, assigned_user: @user, archived_at: Time.current)
    cards(:completed_task).update!(due_date: @today - 2, assigned_user: @user)
    todo_items(:recently_completed).update!(due_date: @today - 1, assigned_user: @user)
    todo_items(:other_item).update!(due_date: @today - 1)

    deleted_board = Tool.create!(name: "Old Board", tool_type: tool_types(:board), owner: @user)
    deleted_board.board.columns.first.cards.create!(title: "Deleted board card", due_date: @today, assigned_user: @user)
    deleted_board.soft_delete!

    work = AssignedWork.new(@user, today: @today)

    assert_empty work.entries
    assert_equal({ overdue: 0, today: 0, next_7_days: 0, later: 0, total: 0 }, work.counts)
    assert_equal 0, AssignedWork.overdue_count_for(@user, today: @today)
  end

  test "keeps cards on a single-column board while leaving out the last column on multi-column boards" do
    only_column = boards(:shared).columns.create!(name: "Doing", position: 0)
    card = only_column.cards.create!(title: "Solo column card", due_date: @today - 1, assigned_user: @user)

    assert_includes AssignedWork.new(@user, today: @today).entries.map(&:title), card.title
    assert_equal 1, AssignedWork.overdue_count_for(@user, today: @today)

    boards(:shared).columns.create!(name: "Done", position: 1).cards.create!(
      title: "Finished card", due_date: @today - 1, assigned_user: @user
    )

    assert_equal [ card.title ], AssignedWork.new(@user, today: @today).entries.map(&:title)
    assert_equal 1, AssignedWork.overdue_count_for(@user, today: @today)
  end

  test "mine filter returns only items assigned to the user" do
    cards(:first_task).update!(due_date: @today - 1, assigned_user: @user)
    cards(:second_task).update!(due_date: @today + 1, assigned_user: nil)
    todo_items(:pending_one).update!(assigned_user: @user, due_date: nil)
    todo_items(:pending_two).update!(due_date: @today + 2, assigned_user: nil)

    column = boards(:shared).columns.create!(name: "Doing", position: 0)
    column.cards.create!(title: "Teammate deadline", due_date: @today + 1, assigned_user: users(:two))

    all_work = AssignedWork.new(@user, today: @today)
    mine_work = AssignedWork.new(@user, mine: true, today: @today)

    assert_includes all_work.entries.map(&:title), "Teammate deadline"
    assert_includes all_work.entries.map(&:title), cards(:second_task).title
    assert_equal [ cards(:first_task).title, todo_items(:pending_one).title ], mine_work.entries.map(&:title)
  end

  test "due filter narrows to overdue, today, week, or later" do
    cards(:first_task).update!(due_date: @today - 1, assigned_user: @user)
    todo_items(:pending_one).update!(due_date: @today, assigned_user: @user)
    cards(:second_task).update!(due_date: @today + 5, assigned_user: @user)
    todo_items(:pending_two).update!(due_date: @today + 10, assigned_user: @user)
    cards(:third_task).update!(due_date: nil, assigned_user: @user)

    assert_equal [ cards(:first_task).title ], AssignedWork.new(@user, due: "overdue", today: @today).entries.map(&:title)
    assert_equal [ cards(:first_task).title, todo_items(:pending_one).title ],
      AssignedWork.new(@user, due: "today", today: @today).entries.map(&:title)
    assert_equal [ cards(:first_task).title, todo_items(:pending_one).title, cards(:second_task).title ],
      AssignedWork.new(@user, due: "week", today: @today).entries.map(&:title)
    assert_equal [ todo_items(:pending_two).title, cards(:third_task).title ],
      AssignedWork.new(@user, due: "later", today: @today).entries.map(&:title)
  end

  test "kind filter narrows to cards or todos" do
    cards(:first_task).update!(due_date: @today, assigned_user: @user)
    todo_items(:pending_one).update!(due_date: @today, assigned_user: @user)

    assert_equal [ cards(:first_task).title ], AssignedWork.new(@user, kind: "card", today: @today).entries.map(&:title)
    assert_equal [ todo_items(:pending_one).title ], AssignedWork.new(@user, kind: "todo", today: @today).entries.map(&:title)
  end

  test "overdue_count_for counts only open overdue items assigned to the user and excludes last-column cards" do
    cards(:first_task).update!(due_date: @today - 1, assigned_user: @user)
    todo_items(:pending_one).update!(due_date: @today - 3, assigned_user: @user)
    cards(:second_task).update!(due_date: @today - 1, assigned_user: nil)
    todo_items(:pending_two).update!(due_date: @today, assigned_user: @user)
    cards(:third_task).update!(due_date: @today - 1, assigned_user: @user, archived_at: Time.current)
    cards(:completed_task).update!(due_date: @today - 2, assigned_user: @user)
    todo_items(:other_item).update!(due_date: @today - 1, assigned_user: users(:two))

    shared_column = boards(:shared).columns.create!(name: "Doing", position: 0)
    shared_column.cards.create!(title: "Teammate overdue", due_date: @today - 2, assigned_user: users(:two))

    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" }
    count = ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      AssignedWork.overdue_count_for(@user, today: @today)
    end

    assert_equal 2, count
    assert_equal 2, queries.size
  end

  test "caps each group at GROUP_LIMIT entries while keeping full per-group totals in counts" do
    column = columns(:todo)
    105.times do |index|
      column.cards.create!(
        title: format("Overdue %03d", index),
        due_date: @today - (index + 1),
        assigned_user: @user,
        position: index + 10
      )
    end

    work = AssignedWork.new(@user, today: @today)

    assert_equal AssignedWork::GROUP_LIMIT, work.grouped[:overdue].size
    assert_equal 105, work.counts[:overdue]
    assert_equal 105, work.counts[:total]
    assert_equal "Overdue 104", work.grouped[:overdue].first.title
    assert_equal "Overdue 005", work.grouped[:overdue].last.title
  end

  test "entries include deep link path, ref, container, and tool" do
    cards(:first_task).update!(due_date: @today, assigned_user: @user, color: "blue")
    todo_items(:pending_one).update!(due_date: @today + 1, assigned_user: @user, recurrence_rule: "weekly")

    card_entry, todo_entry = AssignedWork.new(@user, today: @today).entries

    assert_equal "card", card_entry.kind
    assert_equal "#{tools(:project_board).id}/#{cards(:first_task).id}", card_entry.ref
    assert_equal columns(:todo).name, card_entry.container
    assert_equal "blue", card_entry.color
    assert_equal "/tools/#{tools(:project_board).id}/board?card=#{cards(:first_task).id}", card_entry.path

    assert_equal "todo", todo_entry.kind
    assert_equal "#{tools(:my_todos).id}/#{todo_items(:pending_one).id}", todo_entry.ref
    assert_equal todo_lists(:main).title, todo_entry.container
    assert_equal "weekly", todo_entry.recurrence_rule
    assert_equal "/tools/#{tools(:my_todos).id}/todo?item=#{todo_items(:pending_one).id}", todo_entry.path
  end
end
