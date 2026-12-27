# frozen_string_literal: true

# Two-factor secrets stood in the database as they are. They are encrypted now, in the same
# column, the way User#otp_secret reads them. The version before this one can't read them:
# roll this migration back before going back to it.
class EncryptOtpSecretsOfUsers < ActiveRecord::Migration[8.1]
  class User < ActiveRecord::Base
    self.table_name = "users"
  end

  READABLE = /\A[A-Z2-7]+=*\z/i

  def up
    users_with_secret.each do |user|
      next unless user.otp_secret.match?(READABLE)

      user.update_columns(otp_secret: encryptor.encrypt_and_sign(user.otp_secret))
    end
  end

  # All of them or none: a secret that can't be read would keep its owner out of the version before
  def down
    encrypted = users_with_secret.reject { |user| user.otp_secret.match?(READABLE) }
    secrets = encrypted.index_with { |user| decrypt(user.otp_secret) }
    unreadable = secrets.select { |_user, secret| secret.nil? }.keys

    if unreadable.any?
      raise ActiveRecord::IrreversibleMigration, <<~MESSAGE
        The two-factor secrets of these users can't be decrypted with this SECRET_KEY_BASE: #{unreadable.map(&:id).join(", ")}.
        Nothing was changed. Use the key they were encrypted with, or reset two-factor for these users first.
      MESSAGE
    end

    secrets.each { |user, secret| user.update_columns(otp_secret: secret) }
  end

  private

  def users_with_secret
    User.where.not(otp_secret: [ nil, "" ]).order(:id).to_a
  end

  def decrypt(stored)
    encryptor.decrypt_and_verify(stored)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    nil
  end

  def encryptor
    @encryptor ||= ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key("users/otp_secret", 32))
  end
end
