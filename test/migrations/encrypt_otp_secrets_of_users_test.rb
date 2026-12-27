# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261227090000_encrypt_otp_secrets_of_users")

class EncryptOtpSecretsOfUsersTest < ActiveSupport::TestCase
  setup do
    @user = users(:with_otp)
    @secret = ROTP::Base32.random
    store @user, @secret
  end

  test "encrypts the secrets, and codes from the app keep working" do
    migrate :up

    assert_not_includes stored(@user), @secret
    assert_equal @secret, @user.reload.otp_secret
    assert @user.verify_otp(ROTP::TOTP.new(@secret).now)
    assert_nil stored(users(:one)), "someone without two-factor still has none"
  end

  test "running it again leaves an encrypted secret alone" do
    migrate :up

    assert_no_changes -> { stored(@user) } do
      migrate :up
    end
  end

  test "rolling back puts the secrets back as they were" do
    migrate :up
    users(:one).update!(otp_secret: "JBSWY3DPEHPK3PXP")
    store users(:two), "KRSXG5CTMVRXEZLU"

    migrate :down

    assert_equal @secret, stored(@user)
    assert_equal "JBSWY3DPEHPK3PXP", stored(users(:one))
    assert_equal "KRSXG5CTMVRXEZLU", stored(users(:two))
  end

  test "rolling back changes nothing when a secret can't be decrypted" do
    migrate :up
    store users(:two), ActiveSupport::MessageEncryptor.new(SecureRandom.random_bytes(32)).encrypt_and_sign(@secret)

    assert_no_changes -> { [ stored(@user), stored(users(:two)) ] } do
      error = assert_raises(ActiveRecord::IrreversibleMigration) { migrate :down }
      assert_includes error.message, users(:two).id.to_s
    end
  end

  private

  def migrate(direction)
    ActiveRecord::Migration.suppress_messages { EncryptOtpSecretsOfUsers.new.public_send(direction) }
  end

  def store(user, value)
    User.where(id: user.id).update_all(otp_secret: value)
  end

  def stored(user)
    User.where(id: user.id).pick(:otp_secret)
  end
end
