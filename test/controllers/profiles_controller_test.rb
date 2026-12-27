# frozen_string_literal: true

require "test_helper"

class ProfilesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as @user
  end

  test "edit renders profile form with sessions" do
    get edit_profile_path
    assert_response :success
  end

  test "the avatar on the profile form is the big one" do
    get edit_profile_path

    assert_select ".avatar.avatar-2xl[data-avatar-hue]"
  end

  test "the profile page has a title, the profile dialog needs none" do
    get edit_profile_path
    assert_select "title", "Profile - Dobase"

    get edit_profile_path, headers: { "Turbo-Frame" => "profile-form" }
    assert_response :success
  end

  test "how much to hear is chosen on the notifications tab, beside the tools that are muted" do
    tools(:shared_board).collaborators.find_by!(user: @user).mute!

    get edit_profile_path

    assert_select "select[name='user[notification_level]'] option[selected]", text: "Everything"
    assert_select "ul[aria-label='Muted tools'] li", text: /#{tools(:shared_board).name}/
    assert_select "ul[aria-label='Muted tools'] a[href='#{tool_mute_path(tools(:shared_board))}'][data-turbo-method='delete']", text: "Unmute"

    patch profile_path, params: { tab: "notifications", user: { notification_level: "mentions" } }

    assert_redirected_to edit_profile_path(tab: "notifications")
    assert_equal "mentions", @user.reload.notification_level
  end

  test "update profile details without password" do
    patch profile_path, params: { tab: "profile", user: { first_name: "Updated", last_name: "Name", email_address: @user.email_address, password: "", password_confirmation: "" } }
    assert_redirected_to edit_profile_path(tab: "profile")

    @user.reload
    assert_equal "Updated", @user.first_name
  end

  test "update with blank password does not change password digest" do
    original_digest = @user.password_digest

    patch profile_path, params: { user: { first_name: @user.first_name, last_name: @user.last_name, email_address: @user.email_address, password: "", password_confirmation: "" } }
    assert_redirected_to edit_profile_path

    @user.reload
    assert_equal original_digest, @user.password_digest
  end

  test "update password with valid confirmation" do
    assert_enqueued_email_with SecurityMailer, :password_changed, args: [ @user ] do
      patch profile_path, params: { tab: "security", user: { first_name: @user.first_name, last_name: @user.last_name, email_address: @user.email_address, password: "newpassword123", password_confirmation: "newpassword123", current_password: "password" } }
    end
    assert_redirected_to edit_profile_path(tab: "security")

    @user.reload
    assert @user.authenticate("newpassword123")
  end

  test "changing email address requires the current password" do
    old_email = @user.email_address

    assert_no_enqueued_emails do
      patch profile_path, params: { tab: "profile", user: { email_address: "new@example.com" } }
    end

    assert_response :unprocessable_entity
    assert_equal old_email, @user.reload.email_address
    assert_includes response.body, "Your current password is incorrect"
  end

  test "changing email address with current password notifies both old and new addresses" do
    old_email = @user.email_address

    assert_enqueued_emails 2 do
      patch profile_path, params: { tab: "profile", user: { email_address: "new@example.com", current_password: "password" } }
    end

    assert_redirected_to edit_profile_path(tab: "profile")
    assert_equal "new@example.com", @user.reload.email_address
    assert_enqueued_email_with SecurityMailer, :email_changed, args: [ @user, old_email, old_email ]
    assert_enqueued_email_with SecurityMailer, :email_changed, args: [ @user, old_email, "new@example.com" ]
  end

  test "deletion page lists sole-owned shared tools with links to make someone owner" do
    get new_profile_deletion_path
    assert_response :success
    assert_includes response.body, "2 tools you are the sole owner of will be deleted for 1 other person."
    assert_select "a[href='#{edit_tool_path(tools(:shared_board), tab: "collaborators")}']", text: "Make someone owner"
    assert_select "a[href='#{edit_tool_path(tools(:shared_docs), tab: "collaborators")}']", text: "Make someone owner"
  end

  test "destroy requires current password" do
    assert_no_difference "User.count" do
      delete profile_path
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Incorrect password"
    assert User.exists?(@user.id)
  end

  test "destroy with wrong password in dialog returns turbo stream error" do
    assert_no_difference "User.count" do
      delete profile_path, params: { dialog: "1", password: "wrong" }, as: :turbo_stream
    end
    assert_response :unprocessable_entity
    assert_select "turbo-stream[action=update][target=profile-form] template" do
      assert_select ".flash-alert", text: /Incorrect password/
    end
  end

  test "destroy deletes account with password and notifies collaborators of sole-owned tools" do
    shared = tools(:shared_board)
    other = users(:two)

    assert_difference "User.count", -1 do
      delete profile_path, params: { password: "password" }
    end
    assert_redirected_to new_session_path
    assert_not Tool.exists?(shared.id)
    assert other.notifications.joins(:event).where(noticed_events: { type: "ToolDeletedNotifier" }).exists?
  end

  test "destroy with two-factor authentication requires a valid verification code" do
    otp_user = users(:with_otp)
    sign_in_as otp_user

    assert_no_difference "User.count" do
      delete profile_path, params: { password: "password", code: "000000" }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Invalid code"

    valid_code = otp_user.otp.now
    assert_difference "User.count", -1 do
      delete profile_path, params: { password: "password", code: valid_code }
    end
    assert_redirected_to new_session_path
  end

  test "deleting an account takes a recovery code, which fits in its field" do
    otp_user = users(:with_otp)
    code = otp_user.generate_recovery_codes.first
    sign_in_as otp_user

    get new_profile_deletion_path
    assert_select "input[name=code]:not([inputmode])" do |fields|
      assert_operator fields.first["maxlength"].to_i, :>=, code.length
    end

    assert_difference "User.count", -1 do
      delete profile_path, params: { password: "password", code: code }
    end
    assert_redirected_to new_session_path
  end

  test "deleting an account whose tool lives on with a co-owner keeps what they wrote" do
    tool = tools(:shared_board)
    tool.collaborators.find_by(user: users(:two)).update!(role: "owner")
    card = tool.board.columns.create!(name: "Doing", position: 0).cards.create!(title: "Plan", created_by: @user, updated_by: @user)

    assert_difference "User.count", -1 do
      delete profile_path, params: { password: "password" }
    end

    assert_redirected_to new_session_path
    assert Tool.exists?(tool.id)
    assert_nil card.reload.created_by
  end

  test "changing the password needs the current one" do
    old_digest = @user.password_digest

    patch profile_path, params: { user: { password: "brand-new-secret", password_confirmation: "brand-new-secret", current_password: "wrong" } }

    assert_response :unprocessable_entity
    assert_equal old_digest, @user.reload.password_digest
  end

  test "a new password signs the other sessions out" do
    other = @user.sessions.create!(user_agent: "Another browser", ip_address: "10.0.0.9")

    patch profile_path, params: { tab: "security", user: { password: "brand-new-secret", password_confirmation: "brand-new-secret", current_password: "password" } }

    assert_redirected_to edit_profile_path(tab: "security")
    assert @user.reload.authenticate("brand-new-secret")
    assert_not Session.exists?(other.id)
    assert Session.exists?(Current.session&.id || @user.sessions.first.id)
  end

  test "the rest of the profile saves without a password" do
    patch profile_path, params: { user: { first_name: "Renamed" } }

    assert_redirected_to edit_profile_path
    assert_equal "Renamed", @user.reload.first_name
  end

  test "a rejected avatar comes back as a form error, not an error page" do
    file = Rack::Test::UploadedFile.new(StringIO.new("not an image"), "text/plain", original_filename: "notes.txt")

    patch profile_path, params: { user: profile_params(avatar: file) }

    assert_response :unprocessable_entity
    assert_includes response.body, "must be an image"
    assert_not @user.reload.avatar.attached?
  end

  test "an oversized avatar comes back as a form error too" do
    file = Rack::Test::UploadedFile.new(StringIO.new("x" * 6.megabytes), "image/png", original_filename: "big.png")

    patch profile_path, params: { user: profile_params(avatar: file) }

    assert_response :unprocessable_entity
    assert_includes response.body, "less than 5MB"
  end

  test "a wrong current password on the profile page is said on that page" do
    patch profile_path, params: { tab: "security", user: { password: "brand-new-secret", password_confirmation: "brand-new-secret", current_password: "wrong" } },
      headers: { "Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml" }

    assert_response :unprocessable_entity
    assert_equal "text/html", response.media_type
    assert_includes response.body, "Your current password is incorrect"
  end

  test "a wrong current password is said in the dialog, on the tab it was typed in" do
    patch profile_path, params: { tab: "security", dialog: "1", user: { password: "brand-new-secret", password_confirmation: "brand-new-secret", current_password: "wrong" } }, as: :turbo_stream

    assert_response :unprocessable_entity
    assert_select "turbo-stream[action=update][target=profile-form] template" do
      assert_select "[data-controller=tabs][data-tabs-open-value=security]"
      assert_select ".flash-alert", text: /Your current password is incorrect/
    end
  end

  test "a new password that is too short is said on the security tab, not on a hidden one" do
    patch profile_path, params: { tab: "security", dialog: "1", user: { password: "short", password_confirmation: "short", current_password: "password" } }, as: :turbo_stream

    assert_response :unprocessable_entity
    assert_select "turbo-stream[action=update][target=profile-form] template" do
      assert_select "[data-tabs-open-value=security]"
      assert_select ".flash-error", text: /too short/
    end
    assert @user.reload.authenticate("password")
  end

  test "a profile that doesn't save is said on its own tab" do
    patch profile_path, params: { tab: "profile", dialog: "1", user: { first_name: "" } }, as: :turbo_stream

    assert_response :unprocessable_entity
    assert_select "turbo-stream[action=update][target=profile-form] template" do
      assert_select "[data-tabs-open-value=profile]"
      assert_select ".flash-error", text: /First name/
    end
  end

  test "every form in the profile says which tab it is on" do
    get edit_profile_path, headers: { "Turbo-Frame" => "profile-form" }

    assert_select "form[action='#{profile_path}']" do |forms|
      forms.each { |form| assert_select form, "input[type=hidden][name=tab]" }
    end
  end

  test "delete account lives in the security danger zone and not in the tab bar" do
    get edit_profile_path

    assert_select ".edit-modal-tabs a[href='#{profile_path}']", count: 0
    assert_select "[data-tab='security'] a[href='#{new_profile_deletion_path}']", text: "Delete account"
  end

  test "security tab shows remaining recovery codes and regeneration form when 2FA is enabled" do
    @user.update!(otp_secret: ROTP::Base32.random, otp_required: true)
    codes = @user.generate_recovery_codes
    @user.verify_recovery_code(codes.first)

    get edit_profile_path(tab: "security")

    assert_includes response.body, "Recovery codes: 7 of 8 remaining"
    assert_select "form[action='#{profile_recovery_codes_path}']"
    assert_select "input[name='user[password]'][minlength='8']"
  end

  test "sessions tab shows platform, activity, and sign out all other sessions" do
    @user.sessions.create!(
      user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/135.0.0.0 Safari/537.36",
      ip_address: "198.51.100.2",
      last_active_at: 10.minutes.ago
    )

    get edit_profile_path(tab: "sessions")

    assert_includes response.body, "Google Chrome on macOS"
    assert_includes response.body, "Active now"
    assert_includes response.body, "Active 10 minutes ago"
    assert_select "a[href='#{profile_other_sessions_path}'][data-turbo-method='delete']", text: "Sign out all other sessions"
  end

  private

  def profile_params(**overrides)
    { first_name: @user.first_name, last_name: @user.last_name, email_address: @user.email_address }.merge(overrides)
  end
end
