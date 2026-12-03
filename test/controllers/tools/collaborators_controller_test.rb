# frozen_string_literal: true

require "test_helper"

module Tools
  class CollaboratorsControllerTest < ActionDispatch::IntegrationTest
    # The settings dialog the invitation form is in
    SETTINGS = { "Turbo-Frame" => "edit-tool-form" }.freeze

    setup do
      @tool = tools(:shared_board)
      @card = boards(:shared).columns.create!(name: "Doing", position: 0).cards.create!(title: "Secret launch plan", position: 0)
      CardAssignmentNotifier.with(card: @card, assigner: users(:one), tool: @tool).deliver(users(:two))
    end

    test "a removed collaborator no longer sees the tool's cards in their notifications" do
      sign_in_as users(:one)
      delete tool_collaborator_path(@tool, collaborators(:two_shared_board))

      sign_in_as users(:two)
      get notifications_path

      assert_response :success
      assert_not_includes response.body, @card.title
    end

    test "leaving a tool you created hands it over to the remaining owner" do
      collaborators(:two_shared_board).update!(role: "owner")
      sign_in_as users(:one)

      delete leave_tool_collaborators_path(@tool)

      assert_equal users(:two), @tool.reload.owner
    end

    test "a collaborator who leaves no longer sees the tool's cards in their notifications" do
      sign_in_as users(:two)
      get notifications_path
      assert_includes response.body, @card.title

      delete leave_tool_collaborators_path(@tool)
      get notifications_path

      assert_not_includes response.body, @card.title
    end

    test "inviting someone again after their invitation expired sends a fresh one" do
      expired = @tool.invitations.create!(email: "newcomer@example.com", invited_by: users(:one))
      expired.update_column(:expires_at, 1.day.ago)
      sign_in_as users(:one)

      post tool_collaborators_path(@tool), params: { email: "newcomer@example.com" }, headers: SETTINGS

      assert_response :success
      assert_select "[data-tab=collaborators] .flash", text: "Invitation sent to newcomer@example.com."
      assert @tool.invitations.active.exists?(email: "newcomer@example.com")
    end

    test "an invitation sent says so in the settings, on the collaborators tab" do
      sign_in_as users(:one)

      post tool_collaborators_path(@tool), params: { email: "friend@example.com" }, headers: SETTINGS

      assert_response :success
      assert_select "turbo-frame#edit-tool-form [data-tabs-open-value=collaborators]"
      assert_select "[data-tab=collaborators] .flash-notice", text: "Invitation sent to friend@example.com."
      assert_select "[data-tab=collaborators] input[name=email]:not([value])"
    end

    test "inviting yourself says why nothing went, and keeps the address" do
      sign_in_as users(:one)

      assert_no_difference -> { Invitation.count } do
        post tool_collaborators_path(@tool), params: { email: users(:one).email_address }, headers: SETTINGS
      end

      assert_response :unprocessable_entity
      assert_select "[data-tabs-open-value=collaborators]"
      assert_select "[data-tab=collaborators] .flash-alert", text: "You cannot invite yourself."
      assert_select "[data-tab=collaborators] input[name=email][value='#{users(:one).email_address}']"
    end

    test "inviting someone twice says the first invitation is still pending" do
      @tool.invitations.create!(email: "newcomer@example.com", invited_by: users(:one))
      sign_in_as users(:one)

      post tool_collaborators_path(@tool), params: { email: "newcomer@example.com" }, headers: SETTINGS

      assert_response :unprocessable_entity
      assert_select "[data-tab=collaborators] .flash-alert", text: "Invitation already pending."
      assert_select "[data-tab=collaborators] input[name=email][value='newcomer@example.com']"
    end

    test "reinviting from a stale declined row says so instead of erroring" do
      declined = @tool.invitations.create!(email: "newcomer@example.com", invited_by: users(:one), status: "declined")
      @tool.invitations.create!(email: "newcomer@example.com", invited_by: users(:one))
      sign_in_as users(:one)

      post tool_resend_invitation_path(@tool, declined)

      assert_redirected_to edit_tool_path(@tool, tab: "collaborators")
      assert_equal "declined", declined.reload.status
    end

    test "an owner can demote another owner to collaborator" do
      other = collaborators(:two_shared_board)
      other.update!(role: "owner")
      sign_in_as users(:one)

      patch tool_collaborator_path(@tool, other), params: { role: "collaborator" }

      assert_redirected_to edit_tool_path(@tool, tab: "collaborators")
      assert_equal "collaborator", other.reload.role
      assert_equal "User Two is now a collaborator.", flash[:notice]
    end

    test "cannot demote the only owner" do
      sole_owner = collaborators(:one_shared_board)
      sign_in_as users(:one)

      patch tool_collaborator_path(@tool, sole_owner), params: { role: "collaborator" }

      assert_redirected_to edit_tool_path(@tool, tab: "collaborators")
      assert_equal "owner", sole_owner.reload.role
      assert_equal "At least one owner is required.", flash[:alert]
    end

    test "demoting the tool creator hands tool ownership to a remaining owner" do
      collaborators(:two_shared_board).update!(role: "owner")
      sign_in_as users(:two)

      patch tool_collaborator_path(@tool, collaborators(:one_shared_board)), params: { role: "collaborator" }

      assert_equal "collaborator", collaborators(:one_shared_board).reload.role
      assert_equal users(:two), @tool.reload.owner
    end

    test "collaborator rows include confirmations for make owner, make collaborator, and remove" do
      @card.update!(assigned_user: users(:two))
      sign_in_as users(:one)

      get edit_tool_path(@tool, tab: "collaborators")
      assert_response :success
      assert_select "#collaborator-#{collaborators(:two_shared_board).id} button[data-turbo-confirm]", count: 2
      assert_includes response.body, "Owners can manage collaborators and delete this tool."
      assert_includes response.body, "their 1 card will be unassigned."

      collaborators(:two_shared_board).update!(role: "owner")
      get edit_tool_path(@tool, tab: "collaborators")
      assert_select "#collaborator-#{collaborators(:two_shared_board).id} button[data-turbo-confirm]", text: "Make collaborator"
    end
  end
end
