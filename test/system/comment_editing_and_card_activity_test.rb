# frozen_string_literal: true

require "application_system_test_case"

class CommentEditingAndCardActivityTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @board = tools(:project_board)
    @todos = tools(:my_todos)
    @card = cards(:first_task)
    @item = todo_items(:pending_one)
    sign_in_as(@user)
  end

  test "a card comment can be edited inline and cancelled, and shows an edited mark once saved" do
    comment = @card.comments.create!(user: @user, body: "<p>Original remark</p>")

    visit tool_board_path(@board)
    open_card(@card)

    comment_selector = "##{ActionView::RecordIdentifier.dom_id(comment)}"
    within("dialog[open]") do
      find("#{comment_selector} .rich-text-content", match: :first).right_click
      find("[role=menuitem]", text: "Edit comment").click

      within(comment_selector) do
        assert_selector "form.comment-edit .ProseMirror", text: "Original remark"
        click_on "Cancel"
        assert_no_selector "form.comment-edit"
        assert_text "Original remark"
        assert_no_selector "[data-comment-edited]"
      end

      find("#{comment_selector} .rich-text-content", match: :first).right_click
      find("[role=menuitem]", text: "Edit comment").click

      within(comment_selector) do
        editable = find("form.comment-edit .ProseMirror")
        editable.click
        editable.send_keys([ :control, "a" ], "Corrected remark")
        click_on "Save"

        assert_no_selector "form.comment-edit"
        assert_text "Corrected remark"
        assert_selector "[data-comment-edited]", text: "edited"
      end
    end

    assert_equal "Corrected remark", comment.reload.body.to_plain_text
    assert_predicate comment.edited_at, :present?
  end

  test "a todo comment can be edited inline from its context menu" do
    comment = @item.comments.create!(user: @user, body: "<p>Draft note</p>")

    visit tool_todo_path(@todos)
    open_item(@item)

    comment_selector = "##{ActionView::RecordIdentifier.dom_id(comment)}"
    within("dialog[open]") do
      find("#{comment_selector} .rich-text-content", match: :first).right_click
      find("[role=menuitem]", text: "Edit comment").click

      within(comment_selector) do
        editable = find("form.comment-edit .ProseMirror")
        editable.click
        editable.send_keys([ :control, "a" ], "Final note")
        click_on "Save"

        assert_text "Final note"
        assert_selector "[data-comment-edited]", text: "edited"
      end
    end

    assert_equal "Final note", comment.reload.body.to_plain_text
    assert_predicate comment.edited_at, :present?
  end

  test "a card shows activity lines interleaved between comments and records moves" do
    @card.comments.create!(user: @user, body: "<p>Before move</p>", created_at: 3.days.ago)
    @card.activities.create!(kind: "moved", detail: "In Progress", user: @user, created_at: 2.days.ago)
    @card.comments.create!(user: @user, body: "<p>After move</p>", created_at: 1.day.ago)

    visit tool_board_path(@board)
    open_card(@card)

    within("dialog[open]") do
      assert_selector "[data-card-activity]", text: /moved this to In Progress/
      find("button[data-card-prop='column']").click
    end
    find(".card-prop-menu:popover-open [role=menuitem]", text: "Done").click
    within("dialog[open]") { assert_selector "[data-card-activity]", text: /moved this to Done/ }
  end

  test "a card folds history lines together with comments above five entries" do
    4.times { |i| @card.activities.create!(kind: "moved", detail: "Stage #{i + 1}", user: @user, created_at: (10 - i).days.ago) }
    3.times { |i| @card.comments.create!(user: @user, body: "<p>Note #{i + 1}</p>", created_at: (5 - i).days.ago) }

    visit tool_board_path(@board)
    open_card(@card)

    within("dialog[open]") do
      assert_text "Note 3"
      assert_no_text "moved this to Stage 1"
      find("summary", text: "Show 2 earlier").click
      assert_text "moved this to Stage 1"
      assert_selector "summary", text: "Hide earlier"
    end
  end

  private

  def open_card(card)
    wait_for_turbo
    wait_for_stimulus "board"
    find("[data-card-id='#{card.id}']").click
    assert_selector "dialog[open] [data-controller='board-card']", wait: 10
  end

  def open_item(item)
    wait_for_turbo
    wait_for_stimulus "todo"
    find("[data-action~='click->todo#openItem'][data-item-id='#{item.id}']").click
    assert_selector "dialog[open] [data-controller='todo-item']", wait: 10
  end
end
