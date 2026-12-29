# frozen_string_literal: true

require "test_helper"

class InvitationTest < ActiveSupport::TestCase
  setup do
    @owner = users(:one)
    @invitee = users(:two)
    @board = tools(:project_board)
    @todos = tools(:my_todos)
  end

  test "parse_emails handles commas, semicolons, newlines, spaces, and display names" do
    input = "Alice <alice@example.com>, bob@example.com; CAROL@example.com\ndave@example.com eve@example.com alice@example.com"

    assert_equal %w[alice@example.com bob@example.com carol@example.com dave@example.com eve@example.com],
      Invitation.parse_emails(input)
  end

  test "expired scope and predicate agree on pending invitations past expires_at" do
    active = @board.invitations.create!(email: "active@example.com", invited_by: @owner)
    expired = @todos.invitations.create!(email: "expired@example.com", invited_by: @owner)
    expired.update_column(:expires_at, 1.hour.ago)
    declined = @todos.invitations.create!(email: "declined@example.com", invited_by: @owner, status: "declined")
    declined.update_column(:expires_at, 1.hour.ago)

    assert_includes Invitation.active, active
    assert_not_includes Invitation.expired, active
    assert_includes Invitation.expired, expired
    assert_not_includes Invitation.active, expired
    assert expired.expired?
    assert_not_includes Invitation.expired, declined
  end

  test "accept! notifies the inviter and removes the invitee's invitation notification" do
    invitation = @board.invitations.create!(email: @invitee.email_address, invited_by: @owner)
    ToolInvitationNotifier.with(
      invitation: invitation, tool: @board, invited_by: @owner, recipient_user: @invitee
    ).deliver(@invitee)

    assert_equal 1, @invitee.notifications.count

    invitation.accept!(@invitee)

    assert_equal 0, @invitee.notifications.reload.count
    answer = @owner.notifications.reload.last
    assert_equal "InvitationAnsweredNotifier", answer.event.type
    assert_equal "User Two accepted your invitation to Project Board", answer.message
    assert_equal "/tools/#{@board.id}/edit?tab=collaborators", answer.url
  end

  test "decline! notifies the inviter and removes the invitee's invitation notification" do
    invitation = @board.invitations.create!(email: @invitee.email_address, invited_by: @owner)
    ToolInvitationNotifier.with(
      invitation: invitation, tool: @board, invited_by: @owner, recipient_user: @invitee
    ).deliver(@invitee)

    invitation.decline!(respondent: @invitee)

    assert_equal 0, @invitee.notifications.reload.count
    answer = @owner.notifications.reload.last
    assert_equal "InvitationAnsweredNotifier", answer.event.type
    assert_equal "User Two declined your invitation to Project Board", answer.message
  end

  test "accept_all! joins all tools, clears the batch notification, and sends one notification per inviter" do
    inv1 = @board.invitations.create!(email: @invitee.email_address, invited_by: @owner)
    inv2 = @todos.invitations.create!(email: @invitee.email_address, invited_by: @owner)
    ToolInvitationNotifier.with(
      invitation: inv1, tool: @board, invited_by: @owner, recipient_user: @invitee, tool_ids: [ @board.id, @todos.id ]
    ).deliver(@invitee)

    assert_difference -> { @owner.notifications.count }, 1 do
      Invitation.accept_all!([ inv1, inv2 ], @invitee)
    end

    assert @board.accessible_by?(@invitee)
    assert @todos.accessible_by?(@invitee)
    assert_equal 0, @invitee.notifications.reload.count
    assert_equal "User Two accepted your invitations to 2 tools", @owner.notifications.reload.last.message
  end

  test "destroying an invitation removes the invitee's notification" do
    invitation = @board.invitations.create!(email: @invitee.email_address, invited_by: @owner)
    ToolInvitationNotifier.with(
      invitation: invitation, tool: @board, invited_by: @owner, recipient_user: @invitee
    ).deliver(@invitee)

    invitation.destroy!

    assert_equal 0, @invitee.notifications.reload.count
  end

  test "cleanup_notifications_for keeps a batch notification until all of its tools are spent" do
    inv1 = @board.invitations.create!(email: @invitee.email_address, invited_by: @owner)
    inv2 = @todos.invitations.create!(email: @invitee.email_address, invited_by: @owner)
    ToolInvitationNotifier.with(
      invitation: inv1, tool: @board, invited_by: @owner, recipient_user: @invitee, tool_ids: [ @board.id, @todos.id ]
    ).deliver(@invitee)

    inv1.accept!(@invitee)

    assert_equal 1, @invitee.notifications.reload.count
    notification = @invitee.notifications.first
    assert_equal "User One invited you to collaborate on My Todos", notification.message
    assert_equal "/invitations/#{inv2.token}/accept", notification.url

    inv2.update_column(:expires_at, 1.minute.ago)
    Invitation.cleanup_notifications_for(@invitee)

    assert_equal 0, @invitee.notifications.reload.count
  end

  test "known_collaborators lists people from other shared tools, excluding members of the current tool" do
    assert_includes @owner.known_collaborators(excluding_tool: @board), @invitee
    assert_not_includes @owner.known_collaborators(excluding_tool: @board), @owner
    assert_not_includes @owner.known_collaborators(excluding_tool: tools(:shared_board)), @invitee

    # A tool in the trash is nobody's to be known from
    @owner.collaborations.includes(:tool).map(&:tool).select { |tool| tool.accessible_by?(@invitee) }.each(&:soft_delete!)
    assert_not_includes @owner.known_collaborators(excluding_tool: @board), @invitee
  end
end
