# frozen_string_literal: true

require "test_helper"

class AccountInvitationTest < ActiveSupport::TestCase
  setup do
    @admin = users(:one)
  end

  test "generates a token, 7-day expiry, and normalizes email" do
    invitation = AccountInvitation.create!(email: "  PRIYA@EXAMPLE.COM ", invited_by: @admin)

    assert_equal "priya@example.com", invitation.email
    assert invitation.token.present?
    assert invitation.acceptable?
    assert_in_delta 7.days.from_now, invitation.expires_at, 5.seconds
  end

  test "cannot invite an email that already has an account" do
    invitation = AccountInvitation.new(email: users(:two).email_address, invited_by: @admin)

    assert_not invitation.valid?
    assert_includes invitation.errors[:email], "already has an account"
  end

  test "cannot create duplicate pending invitations for the same email" do
    AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    duplicate = AccountInvitation.new(email: "priya@example.com", invited_by: @admin)

    assert_not duplicate.valid?
    assert_includes duplicate.errors[:email], "has already been invited"
  end

  test "can reinvite after an invitation is declined" do
    first = AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    first.decline!

    second = AccountInvitation.new(email: "priya@example.com", invited_by: @admin)
    assert second.valid?
  end

  test "accept! marks accepted even after the user record has been created" do
    invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    User.create!(first_name: "Priya", last_name: "Patel", email_address: "priya@example.com", password: "password123")

    invitation.accept!

    assert_equal "accepted", invitation.reload.status
    assert invitation.accepted_at.present?
    assert_not invitation.acceptable?
  end

  test "expired invitation is not acceptable" do
    invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    invitation.update_column(:expires_at, 1.minute.ago)

    assert invitation.expired?
    assert_not invitation.acceptable?
  end
end
