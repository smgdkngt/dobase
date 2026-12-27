# frozen_string_literal: true

require "test_helper"

module Rooms
  # Every way someone loses access to a room's tool also takes them out of its call,
  # at once and again when the tokens from before that have run out
  class EndAccessTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    setup do
      @tool = tools(:my_room)
      @user = users(:two)
      @collaborator = @tool.collaborators.create!(user: @user, role: "collaborator")
    end

    test "someone removed from the tool" do
      assert_ends_access(@tool.id, @user.id) { @collaborator.destroy! }
    end

    test "someone whose account is deactivated" do
      assert_ends_access(@tool.id, @user.id) { @user.deactivate! }
    end

    test "someone whose account is deleted" do
      assert_ends_access(@tool.id, @user.id) { @user.destroy! }
    end

    test "everyone, when the tool goes to the trash" do
      assert_ends_access(@tool.id) { @tool.soft_delete! }
    end

    test "everyone, when the tool is deleted" do
      assert_ends_access(@tool.id) { @tool.destroy! }
    end

    test "nobody, when a tool changes or comes back from the trash" do
      @tool.update_columns(deleted_at: 1.day.ago)

      assert_no_enqueued_jobs(only: EndAccessJob) do
        @tool.restore!
        @tool.update!(name: "Standup")
      end
    end

    test "nothing is asked for a tool without a room" do
      assert_no_enqueued_jobs(only: EndAccessJob) { collaborators(:two_shared_board).destroy! }
    end

    private

    def assert_ends_access(*args, &block)
      freeze_time do
        assert_enqueued_jobs(2, only: EndAccessJob, &block)
        assert_enqueued_with(job: EndAccessJob, args: args)
        assert_enqueued_with(job: EndAccessJob, args: [ args.first, args.second, { again: 1 } ], at: Room::CHECK_AGAIN_AFTER.from_now)
      end
    end
  end
end
