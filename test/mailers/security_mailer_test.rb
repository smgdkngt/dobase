# frozen_string_literal: true

require "test_helper"

class SecurityMailerTest < ActionMailer::TestCase
  include Rails.application.routes.url_helpers

  def default_url_options
    Rails.application.config.action_mailer.default_url_options
  end

  setup do
    @user = users(:one)
  end

  test "password_changed alerts the user and links to security settings" do
    mail = SecurityMailer.password_changed(@user)

    assert_equal [ @user.email_address ], mail.to
    assert_equal "Your Dobase password was changed", mail.subject
    assert_includes mail.text_part.body.to_s, @user.email_address
    assert_includes mail.text_part.body.to_s, edit_profile_url(tab: "security")
    assert_includes mail.html_part.body.to_s, "Your password was changed"
  end

  test "email_changed notifies the given recipient with old and new addresses" do
    @user.update!(email_address: "new@example.com")
    mail = SecurityMailer.email_changed(@user, "one@example.com", "one@example.com")

    assert_equal [ "one@example.com" ], mail.to
    assert_equal "Your Dobase email address was changed", mail.subject
    assert_includes mail.text_part.body.to_s, "one@example.com"
    assert_includes mail.text_part.body.to_s, "new@example.com"
    assert_includes mail.html_part.body.to_s, "Your email address was changed"
  end

  test "two_factor_changed reports enabling and disabling" do
    enabled_mail = SecurityMailer.two_factor_changed(@user, true)
    assert_equal [ @user.email_address ], enabled_mail.to
    assert_equal "Two-factor authentication enabled on Dobase", enabled_mail.subject
    assert_includes enabled_mail.text_part.body.to_s, "turned on"

    disabled_mail = SecurityMailer.two_factor_changed(@user, false)
    assert_equal [ @user.email_address ], disabled_mail.to
    assert_equal "Two-factor authentication disabled on Dobase", disabled_mail.subject
    assert_includes disabled_mail.text_part.body.to_s, "turned off"
  end

  test "security emails respect the user's locale" do
    @user.update!(locale: "nl")
    mail = SecurityMailer.password_changed(@user)

    assert_equal "Je wachtwoord voor Dobase is gewijzigd", mail.subject
  end
end
