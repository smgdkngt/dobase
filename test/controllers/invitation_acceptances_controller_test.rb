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

  test "someone who is on the tool already answers an invitation to their new address, and it holds up no other" do
    @tool.collaborators.create!(user: users(:two), role: "owner")
    declined = invite("new@example.com", tool: Tool.create!(name: "Budget", tool_type: tool_types(:board), owner: users(:one)))
    declined.tool.collaborators.create!(user: users(:two), role: "collaborator")
    accepted = invite("new@example.com")
    users(:two).update!(email_address: "new@example.com")
    sign_in_as users(:two)

    delete invitation_acceptance_path(token: declined.token)
    assert_redirected_to invitation_acceptance_path(token: accepted.token)
    assert_equal "declined", declined.reload.status

    post invitation_acceptance_path(token: accepted.token, all: 1)
    assert_redirected_to tool_path(@tool)
    assert_equal "accepted", accepted.reload.status
    assert @tool.owned_by?(users(:two)), "They keep the role they had"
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

  test "a link shows the other invitations for its address to that address only" do
    invitation = invite("two@example.com")
    invite("two@example.com", tool: Tool.create!(name: "Secret Budget", tool_type: tool_types(:board), owner: users(:one)))

    get invitation_acceptance_path(token: invitation.token)
    follow_redirect!
    assert_select ".invitation-context", text: /Launch Plan/
    assert_not_includes response.body, "Secret Budget"

    sign_in_as User.create!(first_name: "Eve", last_name: "Lee", email_address: "eve@example.com", password: "password-of-eve")
    get invitation_acceptance_path(token: invitation.token)
    assert_includes response.body, "Launch Plan"
    assert_not_includes response.body, "Secret Budget"

    sign_in_as users(:two)
    get invitation_acceptance_path(token: invitation.token)
    assert_includes response.body, "Secret Budget"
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

  # Nobody checks an address someone types: until a link mailed there is used, it says nothing
  test "an address someone gave themselves shows no invitations and no link to them" do
    Invitation.create!(tool: tools(:my_docs), invited_by: users(:one), email: "bob@example.com")
    thief = users(:two)
    sign_in_as thief
    patch profile_path, params: { user: { email_address: "bob@example.com", current_password: "password" } }
    assert_equal "bob@example.com", thief.reload.email_address

    # The link would come from an invitation of one's own, by another account
    invite_from_one("bob@example.com")

    assert_empty links_told(thief)
  end

  test "an invitation told before the address was changed says nothing of the new one" do
    thief = users(:two)
    invite_from_one(thief.email_address, tools: [ tools(:project_board), tools(:my_docs) ])
    assert_not_empty links_told(thief)
    thief.update!(email_address: "bob@example.com")
    [ :project_board, :my_docs ].each { |name| Invitation.create!(tool: tools(name), invited_by: users(:one), email: "bob@example.com") }

    assert_empty links_told(thief)
  end

  test "someone who signed up with an address hears of invitations in the app after using a mailed link" do
    with_open_registration do
      post signup_path, params: { user: { first_name: "Bob", last_name: "B", email_address: "bob@example.com", password: "password123", password_confirmation: "password123" }, altcha: "solved" }
    end
    bob = User.find_by!(email_address: "bob@example.com")
    assert_nil bob.email_confirmed_at

    invitation = invite_from_one("bob@example.com")
    assert_empty links_told(bob)

    sign_in_as bob
    post invitation_acceptance_path(token: invitation.token)
    assert tools(:project_board).accessible_by?(bob)
    assert bob.reload.email_confirmed_at

    invite_from_one("bob@example.com", tools: [ tools(:my_docs) ])
    assert_not_empty links_told(bob)
  end

  test "without a mail server invitations are told in the app to whoever has the address" do
    users(:two).update_column(:email_confirmed_at, nil)
    Rails.application.config.x.sends_mail = false
    invitation = invite_from_one(users(:two).email_address)

    assert_equal [ invitation_acceptance_path(token: invitation.token) ], links_told(users(:two))
    sign_in_as users(:two)
    post invitation_acceptance_path(token: invitation.token)
    assert tools(:project_board).accessible_by?(users(:two))
    assert_nil users(:two).reload.email_confirmed_at
  ensure
    Rails.application.config.x.sends_mail = nil
  end

  private

  def invite_from_one(email, tools: [ tools(:project_board) ])
    session = open_session
    session.post session_path, params: { email_address: users(:one).email_address, password: "password" }
    session.post tool_collaborators_path(tools.first), params: { email: email, tool_ids: tools.drop(1).map(&:id) }
    Invitation.active.find_by!(tool: tools.first, email: email)
  end

  def links_told(user)
    user.notifications.reload.select { |notification| notification.event.type == "ToolInvitationNotifier" }
      .map(&:url).select { |url| url.include?("/invitations/") }
  end

  def with_open_registration
    original = RegistrationsController.instance_method(:verify_altcha)
    RegistrationsController.define_method(:verify_altcha) { true }
    Installation.set_open_registration!(true)
    yield
  ensure
    RegistrationsController.define_method(:verify_altcha, original)
    RegistrationsController.send(:private, :verify_altcha)
  end

  def invite(email, tool: @tool)
    tool.invitations.create!(email: email, invited_by: users(:one))
  end
end
