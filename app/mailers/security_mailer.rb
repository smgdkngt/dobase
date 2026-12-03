# frozen_string_literal: true

class SecurityMailer < ApplicationMailer
  def password_changed(user)
    @user = user
    in_language_of(user) do
      mail(
        to: user.email_address,
        subject: _("Your %{app_name} password was changed", app_name: Rails.application.config.x.app.name)
      )
    end
  end

  def email_changed(user, previous_email, to = user.email_address)
    @user = user
    @previous_email = previous_email
    in_language_of(user) do
      mail(
        to: to,
        subject: _("Your %{app_name} email address was changed", app_name: Rails.application.config.x.app.name)
      )
    end
  end

  def two_factor_changed(user, enabled)
    @user = user
    @enabled = enabled
    in_language_of(user) do
      subject = enabled ?
        _("Two-factor authentication enabled on %{app_name}", app_name: Rails.application.config.x.app.name) :
        _("Two-factor authentication disabled on %{app_name}", app_name: Rails.application.config.x.app.name)
      mail(to: user.email_address, subject: subject)
    end
  end
end
