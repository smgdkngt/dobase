# frozen_string_literal: true

require "application_system_test_case"

class InvitationsTest < ApplicationSystemTestCase
  test "owner invites a colleague across multiple tools using suggestions and Also share, and invitee accepts all at once" do
    board = tools(:project_board)
    todos = tools(:my_todos)
    sign_in_as users(:one)

    visit edit_tool_path(board, tab: "collaborators")
    wait_for_stimulus "invite-recipients"

    assert_selector ".invite-suggestion", text: "User Two"
    find(".invite-suggestion", text: "User Two").click
    assert_selector ".invite-token", text: "User Two"

    find(".invite-also-share-summary").click
    check todos.display_name
    assert_selector "[data-invite-recipients-target='toolCount']", text: "+1"

    click_on "Add"

    assert_text "Invitations sent to two@example.com for 2 tools."
    assert_selector "#invitation-list", text: "two@example.com"

    inv = board.invitations.active.find_by!(email: users(:two).email_address)

    using_session(:invitee) do
      sign_in_as users(:two)
      visit invitation_acceptance_path(token: inv.token)

      assert_text "User One invited you to collaborate on 2 tools"
      assert_text board.display_name
      assert_text todos.display_name

      click_on "Accept all"

      assert_text "You are now a collaborator on 2 tools!"
    end

    assert board.accessible_by?(users(:two))
    assert todos.accessible_by?(users(:two))

    visit notifications_path
    assert_text "User Two accepted your invitations to 2 tools"
  end

  test "cancelling removes a pending invitation cleanly and expired invitations can be resent" do
    board = tools(:project_board)
    pending_inv = board.invitations.create!(email: "cancel-me@example.com", invited_by: users(:one))
    expired_inv = board.invitations.create!(email: "expired-me@example.com", invited_by: users(:one))
    expired_inv.update_column(:expires_at, 3.days.ago)

    sign_in_as users(:one)
    visit edit_tool_path(board, tab: "collaborators")

    within("#invitation-#{pending_inv.id}") { click_on "Cancel" }
    assert_text "Invitation cancelled."
    assert_no_selector "#invitation-#{pending_inv.id}"
    assert_no_text "Declined invitations"

    assert_selector "#expired-invitation-list #invitation-#{expired_inv.id}"
    within("#invitation-#{expired_inv.id}") { click_on "Resend" }
    assert_text "Invitation resent."
    assert_selector "#invitation-list #invitation-#{expired_inv.id}"
  end

  test "inviting from a phone viewport works cleanly" do
    board = tools(:project_board)
    todos = tools(:my_todos)
    sign_in_as users(:one)
    page.driver.browser.manage.window.resize_to(390, 844)

    visit edit_tool_path(board, tab: "collaborators")
    wait_for_stimulus "invite-recipients"

    find(".invite-suggestion", text: "User Two").click
    find(".invite-also-share-summary").click
    check todos.display_name
    click_on "Add"

    assert_text "Invitations sent to two@example.com for 2 tools."
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
