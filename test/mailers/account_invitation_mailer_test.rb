# frozen_string_literal: true

require "test_helper"

class AccountInvitationMailerTest < ActionMailer::TestCase
  setup do
    @inviter = users(:one)
    @invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: @inviter)
  end

  test "invitation has the inviter and app name in the subject" do
    mail = AccountInvitationMailer.invitation(@invitation)

    assert_equal [ "priya@example.com" ], mail.to
    assert_equal "#{@inviter.name} invited you to join #{Rails.application.config.x.app.name}", mail.subject
  end

  test "invitation comes from the configured app sender" do
    mail = AccountInvitationMailer.invitation(@invitation)

    expected = "#{Rails.application.config.x.app.name} <#{Rails.application.config.x.app.from_email}>"
    assert_equal [ Rails.application.config.x.app.from_email ], mail.from
    assert_equal expected, mail[:from].decoded
  end

  test "invitation body links to the acceptance url and mentions the 7-day expiry" do
    mail = AccountInvitationMailer.invitation(@invitation)

    accept_url = "http://example.com/invitations/#{@invitation.token}/accept"
    assert_includes mail.text_part.body.to_s, accept_url
    assert_includes mail.text_part.body.to_s, @inviter.name
    assert_includes mail.text_part.body.to_s, "7 days"
    assert_includes mail.html_part.body.to_s, accept_url
    assert_includes mail.html_part.body.to_s, "7 days"
  end
end
