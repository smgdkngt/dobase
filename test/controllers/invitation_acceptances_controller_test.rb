# frozen_string_literal: true

require "test_helper"

class InvitationAcceptancesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @tool = Tool.create!(name: "Launch Plan", tool_type: tool_types(:board), owner: users(:one))
  end

  test "the invited account accepts and joins the tool" do
    invitation = invite("two@example.com")
    sign_in_as users(:two)

    post invitation_acceptance_path(token: invitation.token)

    assert_redirected_to tool_path(@tool)
    assert @tool.accessible_by?(users(:two))
    assert_equal "accepted", invitation.reload.status
  end

  test "another account can't use the invitation" do
    invitation = invite("someone@example.com")
    sign_in_as users(:two)

    get invitation_acceptance_path(token: invitation.token)
    assert_response :success
    assert_includes response.body, "This invitation is for <strong>someone@example.com</strong>"
    assert_select "button", text: "Accept Invitation", count: 0

    post invitation_acceptance_path(token: invitation.token)

    assert_redirected_to invitation_acceptance_path(token: invitation.token)
    assert_not @tool.accessible_by?(users(:two))
    assert_equal "pending", invitation.reload.status
  end

  test "account invitation sends a new visitor to signup" do
    invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: users(:one))

    get invitation_acceptance_path(token: invitation.token)

    assert_redirected_to signup_path
  end

  test "account invitation tells another signed-in user to sign out" do
    invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: users(:one))
    sign_in_as users(:two)

    get invitation_acceptance_path(token: invitation.token)

    assert_response :success
    assert_includes response.body, "Sign out to create an account with priya@example.com"
  end

  test "declining an account invitation marks it declined" do
    invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: users(:one))

    delete invitation_acceptance_path(token: invitation.token)

    assert_redirected_to root_path
    assert_equal "declined", invitation.reload.status
  end

  test "acceptance page avoids awkward tool type phrasing for Todos" do
    todos = Tool.create!(name: "Launch Tasks", tool_type: tool_types(:todos), owner: users(:one))
    invitation = todos.invitations.create!(email: users(:two).email_address, invited_by: users(:one))
    sign_in_as users(:two)

    get invitation_acceptance_path(token: invitation.token)

    assert_response :success
    assert_not_includes response.body, "this todos"
    assert_includes response.body, "Accepting adds this tool to your workspace."
  end

  test "accepting notifies the inviter and clears the invitee's notification" do
    invitation = invite(users(:two).email_address)
    ToolInvitationNotifier.with(
      invitation: invitation, tool: @tool, invited_by: users(:one), recipient_user: users(:two)
    ).deliver(users(:two))
    sign_in_as users(:two)

    post invitation_acceptance_path(token: invitation.token)

    assert_equal 0, users(:two).notifications.reload.count
    answer = users(:one).notifications.reload.last
    assert_equal "InvitationAnsweredNotifier", answer.event.type
    assert_includes answer.message, "accepted your invitation to Launch Plan"
  end

  test "declining notifies the inviter and clears the invitee's notification" do
    invitation = invite(users(:two).email_address)
    ToolInvitationNotifier.with(
      invitation: invitation, tool: @tool, invited_by: users(:one), recipient_user: users(:two)
    ).deliver(users(:two))
    sign_in_as users(:two)

    delete invitation_acceptance_path(token: invitation.token)

    assert_redirected_to root_path
    assert_equal "declined", invitation.reload.status
    assert_equal 0, users(:two).notifications.reload.count
    answer = users(:one).notifications.reload.last
    assert_equal "InvitationAnsweredNotifier", answer.event.type
    assert_includes answer.message, "declined your invitation to Launch Plan"
  end

  test "multiple open invitations appear together and can all be accepted at once" do
    todos = Tool.create!(name: "Launch Tasks", tool_type: tool_types(:todos), owner: users(:one))
    inv1 = invite(users(:two).email_address)
    inv2 = todos.invitations.create!(email: users(:two).email_address, invited_by: users(:one))
    sign_in_as users(:two)

    get invitation_acceptance_path(token: inv1.token)

    assert_response :success
    assert_includes response.body, "Launch Plan"
    assert_includes response.body, "Launch Tasks"
    assert_select "button", text: "Accept all"

    assert_difference -> { users(:one).notifications.count }, 1 do
      post invitation_acceptance_path(token: inv1.token, all: 1)
    end

    assert_redirected_to tool_path(@tool)
    assert @tool.accessible_by?(users(:two))
    assert todos.accessible_by?(users(:two))
    assert_equal "accepted", inv1.reload.status
    assert_equal "accepted", inv2.reload.status
  end

  test "accepting one invitation when others remain stays on the acceptance page for the rest" do
    todos = Tool.create!(name: "Launch Tasks", tool_type: tool_types(:todos), owner: users(:one))
    inv1 = invite(users(:two).email_address)
    inv2 = todos.invitations.create!(email: users(:two).email_address, invited_by: users(:one))
    sign_in_as users(:two)

    post invitation_acceptance_path(token: inv1.token)

    assert_redirected_to invitation_acceptance_path(token: inv2.token)
    assert @tool.accessible_by?(users(:two))
    assert_not todos.accessible_by?(users(:two))
  end

  test "existing user arriving while signed out sees who invited them on the sign-in page" do
    invitation = invite(users(:two).email_address)

    get invitation_acceptance_path(token: invitation.token)
    assert_redirected_to new_session_path

    follow_redirect!
    assert_response :success
    assert_select ".invitation-context", text: /User One invited you to Launch Plan/
  end

  private

  def invite(email)
    @tool.invitations.create!(email: email, invited_by: users(:one))
  end
end
