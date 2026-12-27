require "test_helper"

class UserTest < ActiveSupport::TestCase
  # Two requests at once: what one of them loaded says nothing of what the other did since
  test "an address changed while the one before it is confirmed isn't confirmed with it" do
    user = users(:two)
    user.update_column(:email_confirmed_at, nil)
    changing, confirming = User.find(user.id), User.find(user.id)

    confirming.confirm_address!(user.email_address)
    changing.update!(email_address: "victim@example.com")
    assert_nil user.reload.email_confirmed_at

    confirming.confirm_address!(confirming.email_address)
    assert_nil user.reload.email_confirmed_at

    user.confirm_address!("victim@example.com")
    assert user.reload.email_confirmed_at
  end

  test "downcases and strips email_address" do
    user = User.new(email_address: " DOWNCASED@EXAMPLE.COM ")
    assert_equal("downcased@example.com", user.email_address)
  end

  test "deleting an account leaves a tool that another owner still owns" do
    tool = tools(:shared_board)
    tool.collaborators.find_by(user: users(:two)).update!(role: "owner")

    users(:one).destroy!

    assert Tool.exists?(tool.id), "co-owned tool was destroyed with its creator"
    assert_equal users(:two), tool.reload.owner
  end

  test "deleting an account destroys a tool nobody else owns" do
    tool = tools(:shared_board)

    users(:one).destroy!

    assert_not Tool.exists?(tool.id)
  end

  test "deleting an account keeps what they wrote in a tool that lives on, without them" do
    author, co_owner = users(:one), users(:two)
    board_tool = tools(:shared_board)
    board_tool.collaborators.find_by(user: co_owner).update!(role: "owner")
    column = board_tool.board.columns.create!(name: "Doing", position: 0)
    card = column.cards.create!(title: "Plan", created_by: author, updated_by: author, assigned_user: author)
    comment = Boards::Comment.create!(card: card, user: author, body: "On it")
    Boards::ColumnCollapse.create!(column: column, user: author)
    invitation = board_tool.invitations.create!(email: "new@example.com", invited_by: author)

    chat_tool = Tool.create!(name: "Talk", owner: author, tool_type: ToolType.find_by(slug: "chat") || ToolType.create!(slug: "chat", name: "Chat", icon: "message-circle"))
    chat_tool.collaborators.create!(user: co_owner, role: "owner")
    message = chat_tool.chat.messages.create!(user: author, body: "Hello")
    message.reactions.create!(user: author, emoji: "👍")

    author.destroy!

    assert_nil card.reload.created_by
    assert_nil card.assigned_user
    assert_nil comment.reload.user
    assert_nil message.reload.user
    assert_empty message.reactions
    assert_not Boards::ColumnCollapse.exists?(user_id: author.id)
    assert_not Invitation.exists?(invitation.id)
    assert_equal "On it", comment.body.to_plain_text
  end

  test "a new comment still needs its author" do
    comment = Boards::Comment.new(card: cards(:first_task), body: "Hi")

    assert_not comment.valid?
    assert_includes comment.errors[:user], "can't be blank"
  end

  test "a default avatar looks the same for the same person, in two different label colours" do
    look = users(:one).avatar_look

    assert_equal look, User.find(users(:one).id).avatar_look
    assert_includes User::AVATAR_HUES, look[:hue]
    assert_includes User::AVATAR_HUES, look[:second]
    assert_not_equal look[:hue], look[:second]
    assert_includes 1..User::AVATAR_PATTERNS, look[:pattern]
  end

  test "people get different default avatars" do
    looks = (1..40).map { |id| User.new(id: id).avatar_look }

    assert_operator looks.uniq.size, :>, 30
    assert_equal User::AVATAR_HUES.sort, looks.map { |look| look[:hue] }.uniq.sort
    looks.each { |look| assert_not_equal look[:hue], look[:second] }
  end

  test "one theme whatever the system says, until there is one for light and one for dark" do
    user = users(:one)
    user.choose_theme("nord")

    assert_equal "nord", user.theme("light").name
    assert_equal "nord", user.theme("dark").name

    user.choose_theme("catppuccin-latte", scheme: "light")
    user.choose_theme("tokyo-night", scheme: "dark")

    assert user.theme_follows_system?
    assert_equal "catppuccin-latte", user.theme("light").name
    assert_equal "tokyo-night", user.theme("dark").name
    # A client that doesn't say which gets the light one
    assert_equal "catppuccin-latte", user.theme.name

    # A theme without a scheme is the one theme again
    user.choose_theme("gruvbox")
    assert_not user.theme_follows_system?
    assert_nil user.dark_theme_name
    assert_equal "gruvbox", user.theme("dark").name
  end

  test "going to two themes and back keeps what is on in the browser that asked" do
    user = users(:one)
    user.choose_theme("tokyo-night")

    # A dark theme becomes the one for dark; light gets the app's own look
    user.follow_system(true, seen_in: "dark")
    assert_equal "tokyo-night", user.theme("dark").name
    assert_nil user.theme("light")

    user.choose_theme("catppuccin-latte", scheme: "light")
    user.follow_system(false, seen_in: "dark")
    assert_not user.theme_follows_system?
    assert_equal "tokyo-night", user.theme.name

    user.choose_theme("catppuccin-latte")
    user.follow_system(true, seen_in: "light")
    assert_equal "catppuccin-latte", user.theme("light").name
    assert_nil user.theme("dark")
    user.follow_system(false, seen_in: "light")
    assert_equal "catppuccin-latte", user.theme("dark").name
  end

  test "color_scheme accepts light, dark, or nil and rejects anything else" do
    user = users(:one)
    user.color_scheme = "dark"
    assert user.valid?
    user.color_scheme = "light"
    assert user.valid?
    user.color_scheme = nil
    assert user.valid?
    user.color_scheme = "sepia"
    assert_not user.valid?
  end

  test "color_scheme picks the matching theme of a pair and leaves a single theme alone" do
    user = users(:one)
    user.choose_theme("catppuccin-latte", scheme: "light")
    user.choose_theme("tokyo-night", scheme: "dark")

    assert_equal "catppuccin-latte", user.worn_theme("light").name
    assert_equal "tokyo-night", user.worn_theme("dark").name

    user.choose_color_scheme("dark")
    assert_equal "dark", user.reload.color_scheme
    assert_equal "tokyo-night", user.worn_theme("light").name

    user.choose_color_scheme("light")
    assert_equal "catppuccin-latte", user.worn_theme("dark").name

    user.choose_color_scheme("system")
    assert_nil user.reload.color_scheme
    assert_equal "tokyo-night", user.worn_theme("dark").name

    user.choose_theme("nord")
    user.choose_color_scheme("light")
    assert_equal "nord", user.worn_theme("light").name
    assert_equal "nord", user.worn_theme("dark").name
  end

  test "a zone a browser names is the app's zone that keeps the same time" do
    assert_equal "Amsterdam", User.time_zone_for("Europe/Amsterdam")
    assert_equal "London", User.time_zone_for("Europe/London")
    assert_equal "Eastern Time (US & Canada)", User.time_zone_for("America/New_York")
    assert_equal "Kolkata", User.time_zone_for("Asia/Calcutta"), "an older name of a zone"
    assert_equal "Eastern Time (US & Canada)", User.time_zone_for("America/Detroit"), "a zone the app has no name for keeps the time of one it has"
    assert_equal "UTC", User.time_zone_for("UTC")
    assert_equal "UTC", User.time_zone_for("Etc/GMT"), "UTC by another name"
    assert_equal "Amsterdam", User.time_zone_for("Amsterdam"), "the app's own names stay as they are"
  end

  test "a zone nobody knows is no zone" do
    assert_nil User.time_zone_for("Mars/Olympus_Mons")
    assert_nil User.time_zone_for("")
    assert_nil User.time_zone_for(nil)
    assert_nil User.time_zone_for("../../etc/passwd")
    assert_nil User.time_zone_for("Europe/" + "x" * 500)
  end

  test "deactivate! signs out sessions, revokes tokens, and blocks authentication" do
    user = users(:two)
    session = user.sessions.create!
    token = user.access_tokens.create!(name: "CLI")
    plaintext = token.token

    user.deactivate!

    assert user.reload.deactivated?
    assert_not user.active?
    assert_not Session.exists?(session.id)
    assert_not AccessToken.exists?(token.id)
    assert_nil AccessToken.authenticate(plaintext)

    user.reactivate!
    assert user.reload.active?
  end

  test "reset_two_factor! clears otp secret, flag, and recovery codes" do
    user = users(:with_otp)
    user.generate_recovery_codes

    user.reset_two_factor!

    user.reload
    assert_not user.otp_required?
    assert_nil user.otp_secret
    assert_nil user.otp_recovery_codes
  end

  test "sole_owned_shared_tools lists only shared tools with no other owner" do
    user = users(:one)
    assert_equal [ tools(:shared_board), tools(:shared_docs) ], user.sole_owned_shared_tools.to_a
    assert_equal 1, user.sole_owned_shared_collaborator_count

    tools(:shared_board).collaborators.find_by!(user: users(:two)).update!(role: "owner")
    assert_equal [ tools(:shared_docs) ], user.sole_owned_shared_tools.to_a
    assert_equal 1, user.sole_owned_shared_collaborator_count
  end

  test "recovery codes are stored as SHA-256 digests and consumed once" do
    user = users(:with_otp)
    codes = user.generate_recovery_codes

    assert_equal User::RECOVERY_CODE_COUNT, codes.size
    assert_equal User::RECOVERY_CODE_COUNT, user.recovery_codes_remaining

    stored = JSON.parse(user.otp_recovery_codes)
    assert stored.all? { |digest| digest.match?(/\A[0-9a-f]{64}\z/) }

    assert user.verify_recovery_code(" #{codes.first.upcase} ")
    assert_equal User::RECOVERY_CODE_COUNT - 1, user.reload.recovery_codes_remaining
    assert_not user.verify_recovery_code(codes.first)
    assert_not user.verify_recovery_code("not-a-code")
    assert_not user.verify_recovery_code("")
    assert user.verify_recovery_code(codes.second.delete("-")), "the dashes are no part of the code"
    assert user.verify_recovery_code(codes.third.tr("-", " "))
  end

  test "recovery codes are too long to guess, in groups, without look-alikes" do
    codes = users(:with_otp).generate_recovery_codes

    codes.each { |code| assert_match(/\A[a-hjkmnp-z2-9]{4}(-[a-hjkmnp-z2-9]{4}){4}\z/, code) }
    assert_operator 20 * Math.log2(User::RECOVERY_CODE_CHARACTERS.uniq.size), :>=, 80
  end

  test "the short recovery codes from before keep working" do
    user = users(:with_otp)
    user.update_column(:otp_recovery_codes, [ OpenSSL::Digest::SHA256.hexdigest("a1b2c3d0") ].to_json)

    assert user.verify_recovery_code("a1b2-c3d0")
    assert_not user.verify_recovery_code("a1b2c3d0")
  end

  test "the two-factor secret is encrypted in the database" do
    user = users(:one)
    secret = ROTP::Base32.random
    user.update!(otp_secret: secret, otp_required: true)

    stored = User.where(id: user.id).pick(:otp_secret)
    assert_not_includes stored, secret
    assert_no_match User::READABLE_OTP_SECRET, stored

    user = User.find(user.id)
    assert_equal secret, user.otp_secret
    assert user.verify_otp(ROTP::TOTP.new(secret).now)
  end

  test "a two-factor secret from before they were encrypted keeps working" do
    user = users(:with_otp)
    secret = ROTP::Base32.random
    User.where(id: user.id).update_all(otp_secret: secret)
    user.reload

    assert_equal secret, user.otp_secret
    assert user.verify_otp(ROTP::TOTP.new(secret).now)
    assert_equal secret, User.where(id: user.id).pick(:otp_secret), "using it doesn't rewrite it"
  end

  test "a code for a secret that was just replaced signs in nobody" do
    user = users(:with_otp)
    code = user.otp.now
    User.where(id: user.id).update_all(otp_secret: ROTP::Base32.random)

    assert_not user.verify_otp(code)
  end

  test "a two-factor code counts once, also for a copy that was loaded before" do
    user = users(:with_otp)
    earlier = User.find(user.id)
    code = user.otp.now

    assert user.verify_otp(code)
    assert_not user.verify_otp(code)
    assert_not earlier.verify_otp(code)

    travel 1.minute
    assert earlier.verify_otp(earlier.otp.now)
  end

  test "a recovery code counts once, also for a copy that was loaded before" do
    user = users(:with_otp)
    code = user.generate_recovery_codes.first
    earlier = User.find(user.id)

    assert user.verify_recovery_code(code)
    assert_not earlier.verify_recovery_code(code)
    assert_equal User::RECOVERY_CODE_COUNT - 1, user.reload.recovery_codes_remaining
  end

  test "legacy bcrypt recovery codes remain verifiable" do
    user = users(:with_otp)
    legacy_codes = [ "abcd1234", "ef567890" ]
    user.update_column(:otp_recovery_codes, legacy_codes.map { |c| BCrypt::Password.create(c).to_s }.to_json)

    assert_equal 2, user.recovery_codes_remaining
    assert user.verify_recovery_code("abcd1234")
    assert_equal 1, user.reload.recovery_codes_remaining
    assert_not user.verify_recovery_code("abcd1234")
  end

  test "recent_tools orders visited tools by last_seen_at descending then unvisited alphabetically" do
    user = users(:one)
    user.collaborations.update_all(last_seen_at: nil)
    tools(:my_todos).collaborators.find_by!(user: user).update_column(:last_seen_at, 2.minutes.ago)
    tools(:my_files).collaborators.find_by!(user: user).update_column(:last_seen_at, 1.minute.ago)

    ordered = user.recent_tools.to_a
    assert_equal [ tools(:my_files), tools(:my_todos) ], ordered.first(2)
    unvisited = ordered.drop(2)
    assert_equal unvisited.map(&:name).sort, unvisited.map(&:name)
  end

  test "workspace_hint_dismissed? reflects workspace_hint_dismissed_at" do
    user = users(:one)
    assert_not user.workspace_hint_dismissed?

    user.update!(workspace_hint_dismissed_at: Time.current)
    assert user.workspace_hint_dismissed?
  end
end
