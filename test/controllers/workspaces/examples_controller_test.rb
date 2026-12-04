# frozen_string_literal: true

require "test_helper"

class Workspaces::ExamplesControllerTest < ActionDispatch::IntegrationTest
  setup do
    create_demo_tool_types
    @newcomer = User.create!(first_name: "Fresh", last_name: "User", email_address: "fresh@example.com", password: "password123")
  end

  test "creates a solo example workspace without mail when the user has no tools" do
    sign_in_as @newcomer
    expected_count = Demo::Workspace.new(@newcomer, solo: true).tool_count

    assert_no_difference -> { User.count } do
      assert_no_difference -> { Mails::Account.count } do
        post workspace_example_path
      end
    end

    assert_match %r{/tools/\d+/board\z}, response.location
    assert_equal "Your example workspace is ready.", flash[:notice]
    board = @newcomer.owned_tools.find_by!(name: "Product Launch")
    assert_equal tool_board_path(board), @newcomer.reload.last_visited_path
    assert_equal expected_count, @newcomer.owned_tools.count
    assert_nil @newcomer.owned_tools.find_by(name: "Mail")
  end

  test "does nothing when the user already has tools" do
    sign_in_as users(:one)

    assert_no_difference -> { Tool.count } do
      post workspace_example_path
    end

    assert_redirected_to root_path
    assert_nil flash[:notice]
  end

  test "a double run builds the example workspace only once" do
    sign_in_as @newcomer

    post workspace_example_path
    assert_match %r{/tools/\d+/board\z}, response.location
    assert_equal "Your example workspace is ready.", flash[:notice]
    follow_redirect! while response.redirect?

    assert_no_difference -> { Tool.count } do
      post workspace_example_path
    end

    assert_redirected_to root_path
    assert_nil flash[:notice]
  end

  test "checks for existing tools atomically under a user lock" do
    sign_in_as @newcomer
    board_type = tool_types(:board)
    locked = false
    built_meanwhile = Module.new do
      define_method(:with_lock) do |*args, &block|
        super(*args) do
          locked = true
          Tool.create!(name: "Racing Board", owner: self, tool_type: board_type)
          block.call
        end
      end
    end
    User.prepend(built_meanwhile)

    assert_difference -> { @newcomer.owned_tools.count }, 1 do
      post workspace_example_path
    end

    assert locked
    assert_redirected_to root_path
    assert_nil flash[:notice]
    assert_equal [ "Racing Board" ], @newcomer.owned_tools.pluck(:name)
  ensure
    built_meanwhile&.remove_method(:with_lock)
  end

  test "in demo mode builds with the visitor's teammates instead of solo" do
    in_demo_mode do
      visitor = Demo.create_visitor!
      teammates = Demo.teammates_of(visitor).order(:id).to_a
      visitor.owned_tools.each(&:soft_delete!)
      sign_in_as visitor

      assert_no_difference -> { User.count } do
        post workspace_example_path
      end

      assert_match %r{/tools/\d+/board\z}, response.location
      assert_equal "Your example workspace is ready.", flash[:notice]
      assert_equal Demo::Workspace.new(visitor, teammates: teammates).tool_count, visitor.accessible_tools.count
      assert visitor.accessible_tools.find_by!(name: "Mail").mail_account.present?
      board = visitor.accessible_tools.find_by!(name: "Product Launch")
      assert_equal teammates.map(&:id).sort, board.users.where.not(id: visitor.id).ids.sort
    end
  end

  test "in demo mode enforces the visitor tool limit using the workspace tool count" do
    in_demo_mode do
      visitor = Demo.create_visitor!
      teammates = Demo.teammates_of(visitor).order(:id).to_a
      visitor.owned_tools.each(&:soft_delete!)
      needed = Demo::Workspace.new(visitor, teammates: teammates).tool_count
      sign_in_as visitor

      stub_const(Demo, :MAX_TOOLS_PER_VISITOR, visitor.owned_tools.count + needed - 1) do
        assert_no_difference -> { Tool.count } do
          post workspace_example_path
        end
        assert_equal "That's as many tools as the demo holds.", flash[:alert]
      end

      stub_const(Demo, :MAX_TOOLS_PER_VISITOR, visitor.owned_tools.count + needed) do
        assert_difference -> { Tool.count }, needed do
          post workspace_example_path
        end
        assert_match %r{/tools/\d+/board\z}, response.location
        assert_equal "Your example workspace is ready.", flash[:notice]
      end
    end
  end

  test "in demo mode solo build uses its own derived tool count for the demo limit" do
    in_demo_mode do
      sign_in_as @newcomer
      solo_count = Demo::Workspace.new(@newcomer, solo: true).tool_count

      stub_const(Demo, :MAX_TOOLS_PER_VISITOR, solo_count - 1) do
        assert_no_difference -> { Tool.count } do
          post workspace_example_path
        end
        assert_equal "That's as many tools as the demo holds.", flash[:alert]
      end

      stub_const(Demo, :MAX_TOOLS_PER_VISITOR, solo_count) do
        assert_difference -> { Tool.count }, solo_count do
          post workspace_example_path
        end
        assert_match %r{/tools/\d+/board\z}, response.location
        assert_equal "Your example workspace is ready.", flash[:notice]
      end
    end
  end

  test "refuses access token requests" do
    post workspace_example_path, headers: api_headers(@newcomer), as: :json

    assert_response :forbidden
    assert_equal 0, @newcomer.owned_tools.count
  end
end
