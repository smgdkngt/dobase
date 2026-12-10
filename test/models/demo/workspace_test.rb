# frozen_string_literal: true

require "test_helper"

class Demo::WorkspaceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    create_demo_tool_types
    @owner = users(:one)
  end

  test "builds every kind of tool for its owner" do
    workspace = Demo::Workspace.new(@owner)

    assert_difference -> { @owner.owned_tools.count }, workspace.tool_count do
      workspace.build
    end

    tools = @owner.owned_tools
    assert_equal %w[boards calendar chat docs files mail room todos], tools.joins(:tool_type).distinct.pluck("tool_types.slug").sort
    assert_equal tools.count, @owner.accessible_tools.count
    assert tools.all? { |tool| tool.owned_by?(@owner) }
    assert_equal [ "Launch", "Team" ], @owner.sidebar_groups.pluck(:name)
  end

  test "what is made for a visitor is no event for anyone" do
    assert_no_difference -> { Event.count } do
      Demo::Workspace.new(@owner).build
    end
  end

  test "shares the team tools with the teammates" do
    Demo::Workspace.new(@owner).build

    board = @owner.owned_tools.find_by!(name: "Product Launch")
    marcus, priya, jake = Demo::Workspace.teammates
    [ marcus, priya, jake ].each { |teammate| assert board.accessible_by?(teammate) }
    assert_not board.owned_by?(marcus)
    assert_not @owner.owned_tools.find_by!(name: "Mail").accessible_by?(marcus)
  end

  test "fills the tools with examples dated from now" do
    travel_to Time.zone.local(2031, 5, 4, 12) do
      Demo::Workspace.new(@owner).build
    end

    board = @owner.owned_tools.find_by!(name: "Product Launch").board
    assert_equal 12, board.cards.count
    assert_equal Date.new(2031, 5, 9), board.cards.find_by!(title: "Write press release for launch day").due_date.to_date
    assert_equal 15, @owner.owned_tools.find_by!(name: "Team Chat").chat.messages.count
    assert_equal 10, @owner.owned_tools.find_by!(name: "Mail").mail_account.messages.count
    assert_equal 12, @owner.owned_tools.find_by!(name: "Team Files").file_items.count
    assert_operator @owner.owned_tools.find_by!(name: "Calendar").calendar_account.events.count, :>=, 17
  end

  test "demo mail board Done column stays populated just after midnight" do
    travel_to Time.zone.local(2031, 5, 4, 0, 15) do
      Demo::Workspace.new(@owner).build
      mail_account = @owner.owned_tools.find_by!(name: "Mail").mail_account
      done_col = Mails::Board.new(mail_account).columns.find { |c| c.key == "done" }
      assert_equal 1, done_col.conversations.size
    end
  end

  test "shares the team tools with the teammates it is given" do
    teammates = %w[Ann Bob Cy].map { |name| User.create!(first_name: name, last_name: "Mate", email_address: "#{name.downcase}@example.com", password: "password123") }

    assert_no_difference -> { User.count } do
      Demo::Workspace.new(@owner, teammates: teammates).build
    end

    board = @owner.owned_tools.find_by!(name: "Product Launch")
    assert_equal teammates.map(&:id).sort, board.users.where.not(id: @owner.id).ids.sort
    assert_equal teammates.first, board.board.cards.find_by!(title: "Write press release for launch day").assigned_user
  end

  test "makes the teammates once" do
    assert_difference -> { User.count }, 3 do
      Demo::Workspace.new(@owner).build
      Demo::Workspace.new(users(:two)).build
    end
  end

  test "reaches no server while building" do
    resolver = RemoteHost.resolver
    RemoteHost.resolver = ->(host) { flunk "looked up #{host}" }

    assert_no_enqueued_jobs only: [ SyncEmailsJob, SyncCalendarsJob, PushEventJob, ImapSyncJob, SyncDraftJob ] do
      Demo::Workspace.new(@owner).build
    end
  ensure
    RemoteHost.resolver = resolver
  end

  test "solo mode builds an example workspace without fake users, extra collaborators, or a mail tool" do
    newcomer = User.create!(first_name: "New", last_name: "Owner", email_address: "new-owner@example.com", password: "password123")
    workspace = Demo::Workspace.new(newcomer, solo: true)
    first_tool = nil

    assert_no_difference -> { User.count } do
      assert_no_difference -> { Event.count } do
        assert_no_difference -> { Mails::Account.count } do
          first_tool = workspace.build
        end
      end
    end

    assert_equal "Product Launch", first_tool.name
    tools = newcomer.owned_tools
    assert_equal workspace.tool_count, tools.count
    assert_equal Demo::Workspace.new(newcomer).tool_count - 1, workspace.tool_count
    assert_equal %w[boards calendar chat docs files room todos], tools.joins(:tool_type).distinct.pluck("tool_types.slug").sort
    assert_nil newcomer.owned_tools.find_by(name: "Mail")
    assert tools.all? { |tool| tool.collaborators.pluck(:user_id) == [ newcomer.id ] }
    assert_equal [ "Launch", "Team" ], newcomer.sidebar_groups.pluck(:name)
    assert_equal 0, newcomer.notifications.count
  end

  test "skips duplicating the owner when included among teammates" do
    teammates = [ @owner, users(:two) ]

    assert_nothing_raised do
      Demo::Workspace.new(@owner, teammates: teammates).build
    end

    board = @owner.owned_tools.find_by!(name: "Product Launch")
    assert board.owned_by?(@owner)
    assert board.accessible_by?(users(:two))
  end
end
