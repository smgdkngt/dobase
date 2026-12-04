# frozen_string_literal: true

require "test_helper"

class Boards::ActivityTest < ActiveSupport::TestCase
  setup do
    @board = tools(:project_board)
    @todo = columns(:todo)
    @in_progress = columns(:in_progress)
    @card = cards(:first_task)
    @user = users(:one)
    @other = users(:two)
    @board.collaborators.find_or_create_by!(user: @other, role: "collaborator")
  end

  test "validates kind inclusion" do
    activity = @card.activities.new(kind: "unknown")
    assert_not activity.valid?
    assert_includes activity.errors[:kind], "is not included in the list"
  end

  test "creating a card records a created activity with column and actor" do
    card = @todo.cards.create!(title: "Track history", position: 9, created_by: @user)

    activity = card.activities.sole
    assert_equal "created", activity.kind
    assert_equal "To Do", activity.detail
    assert_equal @user, activity.user
  end

  test "moving a card to another column records a moved activity" do
    @card.move_to(@in_progress, by: @user)

    activity = @card.activities.sole
    assert_equal "moved", activity.kind
    assert_equal "In Progress", activity.detail
    assert_equal @user, activity.user
  end

  test "reordering within the same column or saving unchanged records no activity" do
    assert_no_difference -> { Boards::Activity.count } do
      @card.move_to(@todo, position: 0, by: @user)
      @card.update!(title: @card.title)
    end
  end

  test "editing title, description, color, or due date records no activity" do
    assert_no_difference -> { Boards::Activity.count } do
      @card.update!(title: "Renamed", description: "<p>More</p>", color: "green", due_date: Date.tomorrow)
    end
  end

  test "archiving and restoring record archived and unarchived activities" do
    @card.update!(archived_at: Time.current, updated_by: @user)
    @card.update!(archived_at: nil, updated_by: @other)

    assert_equal [ [ "archived", @user.id ], [ "unarchived", @other.id ] ],
      @card.activities.order(:id).pluck(:kind, :user_id)
  end

  test "assigning and unassigning record assigned and unassigned activities" do
    @card.update!(assigned_user: @other, updated_by: @user)
    @card.update!(assigned_user: nil, updated_by: @user)

    assert_equal [ [ "assigned", @other.name, @user.id ], [ "unassigned", nil, @user.id ] ],
      @card.activities.order(:id).pluck(:kind, :detail, :user_id)
  end

  test "rolled back save leaves no activity" do
    assert_no_difference -> { Boards::Activity.count } do
      Boards::Card.transaction do
        @card.update!(archived_at: Time.current)
        raise ActiveRecord::Rollback
      end
    end
  end

  test "deleting a card deletes its activities" do
    @card.update!(archived_at: Time.current)
    assert_equal 1, @card.activities.count

    assert_difference -> { Boards::Activity.count }, -1 do
      @card.destroy!
    end
  end

  test "creating a card with an assignee records both created and assigned activities" do
    card = @todo.cards.create!(title: "Assigned on create", position: 10, created_by: @user, assigned_user: @other)

    assert_equal [
      [ "created", "To Do", @user.id ],
      [ "assigned", @other.name, @user.id ]
    ], card.activities.order(:id).pluck(:kind, :detail, :user_id)
  end

  test "moving, archiving, and assigning in one save record independently" do
    @card.update!(column: @in_progress, archived_at: Time.current, assigned_user: @other, updated_by: @user)

    assert_equal [
      [ "moved", "In Progress", @user.id ],
      [ "archived", nil, @user.id ],
      [ "assigned", @other.name, @user.id ]
    ], @card.activities.order(:id).pluck(:kind, :detail, :user_id)

    @card.update!(column: @todo, archived_at: nil, assigned_user: nil, updated_by: @other)

    assert_equal [
      [ "moved", "To Do", @other.id ],
      [ "unarchived", nil, @other.id ],
      [ "unassigned", nil, @other.id ]
    ], @card.activities.order(:id).last(3).map { |a| [ a.kind, a.detail, a.user_id ] }
  end

  test "comment strips trailing empty paragraphs" do
    comment = @card.comments.create!(user: @user, body: "<p>Hello</p><p><br></p><p></p>")
    assert_equal "<p>Hello</p>", comment.body.body.to_html.strip

    blank_comment = @card.comments.new(user: @user, body: "<p></p>")
    assert_not blank_comment.valid?

    todo_comment = todo_items(:pending_one).comments.create!(user: @user, body: "<p>Hi</p><p></p>")
    assert_equal "<p>Hi</p>", todo_comment.body.body.to_html.strip
  end
end
