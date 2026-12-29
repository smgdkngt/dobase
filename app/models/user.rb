# frozen_string_literal: true

class User < ApplicationRecord
  has_secure_password
  has_many :sessions, dependent: :destroy
  has_many :access_tokens, dependent: :destroy
  has_many :mcp_tool_calls, class_name: "Mcp::ToolCall", dependent: :delete_all
  # A new password ends MCP connections and push subscriptions; switching MCP off ends MCP connections
  after_update_commit :end_connections, if: -> { saved_change_to_password_digest? || (saved_change_to_mcp_enabled? && !mcp_enabled?) }
  has_one :workspace_layout, dependent: :delete

  has_many :owned_tools, class_name: "Tool", foreign_key: :owner_id, dependent: :destroy
  # Runs before the dependent: :destroy above, so a tool someone else still owns
  # survives the account that created it.
  before_destroy :hand_over_co_owned_tools, prepend: true
  has_many :collaborations, class_name: "Collaborator", dependent: :destroy
  has_many :room_participants, class_name: "Rooms::Participant", dependent: :delete_all
  has_many :board_column_collapses, class_name: "Boards::ColumnCollapse", dependent: :delete_all
  has_many :sidebar_groups, -> { order(:position) }, class_name: "Sidebar::Group", dependent: :destroy

  has_many :notifications, as: :recipient, dependent: :destroy, class_name: "Noticed::Notification"
  has_many :push_subscriptions, dependent: :delete_all

  scope :active, -> { where(deactivated_at: nil) }
  scope :deactivated, -> { where.not(deactivated_at: nil) }
  scope :admins, -> { where(admin: true) }

  NOTIFICATION_LIMIT = 100
  NOTIFICATION_DIGEST_OPTIONS = %w[off 1_hour 2_hours 4_hours daily].freeze

  # How much someone hears, in the bell and in the digest alike: everything, only what
  # is meant for them, or nothing
  NOTIFICATION_LEVELS = %w[all mentions nothing].freeze
  # What is meant for you: someone named you, gave you something to do, or asked you in
  NOTIFIERS_FOR_YOU = %w[MentionNotifier CardAssignmentNotifier TodoAssignmentNotifier ToolInvitationNotifier InvitationAnsweredNotifier].freeze
  # What tells you something of yours went wrong (a mail that wasn't sent, an account
  # that stopped syncing), which nobody else will tell you: heard at every level
  NOTIFIERS_ALWAYS = %w[MailNotSentNotifier SyncStalledNotifier ToolDeletedNotifier].freeze

  has_one_attached :avatar

  validates :email_address, presence: true, uniqueness: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :first_name, :last_name, presence: true
  validates :locale, inclusion: { in: Translation.locales }, allow_nil: true
  validates :color_scheme, inclusion: { in: Theme::SCHEMES }, allow_nil: true
  validates :clock, inclusion: { in: DateTimeFormat::CLOCKS }, allow_nil: true
  validates :date_order, inclusion: { in: DateTimeFormat::DATE_ORDERS }, allow_nil: true
  normalizes :clock, :date_order, with: ->(value) { value.to_s.strip.presence }

  # Anyone can type anyone's address, so an address counts as someone's own once they used a
  # link that was mailed to it: an invitation is for whoever has the address. A new address
  # starts over. Without a mail server there is no such link, and the address is taken as it is.
  # Written also when it was empty here: another request can have confirmed the old one since.
  before_update if: :will_save_change_to_email_address? do
    self.email_confirmed_at = nil
    email_confirmed_at_will_change!
  end

  def address_known? = email_confirmed_at.present? || !Installation.sends_mail?

  # They used a link that was mailed to this address: only if it is theirs still
  def confirm_address!(address)
    return unless Installation.sends_mail?

    self.class.where(id: id, email_address: address, email_confirmed_at: nil).update_all(email_confirmed_at: Time.current)
  end

  def name = "#{first_name} #{last_name}".strip

  def active? = deactivated_at.nil?

  def deactivated? = deactivated_at.present?

  def workspace_hint_dismissed? = workspace_hint_dismissed_at.present?

  def deactivate!
    transaction do
      update!(deactivated_at: Time.current)
      sessions.destroy_all
      access_tokens.destroy_all
      push_subscriptions.delete_all
    end
    ActionCable.server.remote_connections.where(current_user: self, access_token: nil).disconnect(reconnect: false)
    Rooms::Room.where(tool_id: accessible_tools.select(:id)).find_each { |room| room.remove_from_call(self) }
  end

  def reactivate!
    update!(deactivated_at: nil)
  end

  def reset_two_factor!
    update!(otp_secret: nil, otp_required: false, otp_recovery_codes: nil, otp_last_used_at: nil)
  end

  # The colours this person sees the app in: a palette of their own, a built-in
  # theme, or nil for the app's own look. Someone can have one theme for when their
  # system is light and one for when it is dark (theme_follows_system); then the
  # browser's scheme ("light" or "dark") says which, and nobody's is the light one.
  def theme(scheme = nil)
    return Theme.find(dark_theme_name) if theme_follows_system? && scheme.to_s == "dark"

    Theme.for(theme_name, theme_colors)
  end

  def worn_theme(browser_scheme = nil) = theme(color_scheme || browser_scheme)

  def choose_color_scheme(scheme)
    update!(color_scheme: scheme.to_s.presence_in(Theme::SCHEMES))
    broadcast_theme
  end

  # Takes a built-in theme's name, or a name with a palette. Anything else (nil, an
  # unknown name, a palette that isn't one) goes back to the app's own look.
  #
  # Without a scheme it is the one theme, whatever the system says. With "light" or
  # "dark" it is the theme for that, and the other keeps its own. The dark one is a
  # built-in theme or the app's own dark look; a palette of one's own is the light
  # or the only one.
  def choose_theme(name, colors = nil, scheme: nil)
    palette = Theme.clean_palette(colors)
    mode = colors.to_h.transform_keys(&:to_s)["mode"] if palette
    name = name.to_s.strip.first(60)
    # A desktop on a stock theme sends the colours the built-in one already has
    palette = nil if palette && Theme.find(name)&.style == Theme.new(name: name, palette: palette, mode: mode).style

    chosen = if name.present? && palette
      { theme_name: name, theme_colors: palette.merge("mode" => mode).compact }
    else
      { theme_name: Theme.find(name)&.name, theme_colors: nil }
    end

    case scheme.to_s
    when "dark" then update!(dark_theme_name: Theme.find(name)&.name, theme_follows_system: true)
    when "light" then update!(chosen.merge(theme_follows_system: true))
    else update!(chosen.merge(theme_follows_system: false, dark_theme_name: nil))
    end
    broadcast_theme
  end

  # One theme for light and one for dark, or one for both again. What the browser
  # that asks shows at that moment (seen_in: its scheme) stays what it shows: a dark
  # theme that was the only one becomes the one for dark, and going back to one theme
  # keeps the one that is on.
  def follow_system(on, seen_in: nil)
    return if on == theme_follows_system?

    if on
      dark = theme if theme_colors.blank? && theme&.mode == "dark"
      update!(theme_follows_system: true, dark_theme_name: dark&.name, theme_name: (dark ? nil : theme_name))
    elsif seen_in.to_s == "dark"
      update!(theme_follows_system: false, theme_name: dark_theme_name, theme_colors: nil, dark_theme_name: nil)
    else
      update!(theme_follows_system: false, dark_theme_name: nil)
    end
    broadcast_theme
  end

  # What an avatar falls back to, the same two letters the avatar partial draws
  def initials = "#{first_name.to_s.first}#{last_name.to_s.first}".upcase

  # How those two letters are drawn: in one of the theme's label colours, over a
  # shape in a second one. Always the same for the same person, and spread so that
  # the people of one team seldom look alike (shared/avatar, components.css).
  AVATAR_HUES = %w[red orange yellow green cyan blue purple pink].freeze
  AVATAR_PATTERNS = 6

  def avatar_look
    self.class.look_for("avatar-#{id}")
  end

  # The same colours and shape for the same key every time: a person, or an address in mail
  # Whether a stored last visited path is a tool's page to open again: not a
  # download, and not an answer in another format (a draft's JSON, asked for by a script)
  def self.page_to_return_to?(path)
    path.to_s.start_with?("/tools/") && !path.match?(%r{/download\z}) && !path.match?(%r{\.\w+\z})
  end

  def self.look_for(key)
    seed = Zlib.crc32(key.to_s)
    hue = seed % AVATAR_HUES.size
    second = (hue + 1 + (seed / AVATAR_HUES.size) % (AVATAR_HUES.size - 1)) % AVATAR_HUES.size

    { hue: AVATAR_HUES[hue], second: AVATAR_HUES[second], pattern: (seed / 64) % AVATAR_PATTERNS + 1 }
  end

  # Browsers name some zones as the time zone database did years ago (Chrome says
  # "Asia/Calcutta"), and a server without the database's old names (Debian's and
  # Ubuntu's leave them out) doesn't know those
  BROWSER_ZONE_NAMES = {
    "Asia/Calcutta" => "Asia/Kolkata",
    "Asia/Saigon" => "Asia/Ho_Chi_Minh",
    "Asia/Katmandu" => "Asia/Kathmandu",
    "Asia/Rangoon" => "Asia/Yangon",
    "Europe/Kiev" => "Europe/Kyiv",
    "America/Buenos_Aires" => "America/Argentina/Buenos_Aires",
    "America/Indianapolis" => "America/Indiana/Indianapolis",
    "America/Louisville" => "America/Kentucky/Louisville",
    "America/Godthab" => "America/Nuuk",
    "Atlantic/Faeroe" => "Atlantic/Faroe",
    "Pacific/Enderbury" => "Pacific/Kanton"
  }.freeze

  # The app's name for a time zone that a browser or a program names: one of the
  # app's own names ("Amsterdam") as it is, an IANA one ("Europe/Amsterdam", or an
  # older name like "Asia/Calcutta") as the zone that is the same place, and failing
  # that, one that keeps the same time all year ("America/Detroit" is Eastern Time).
  # Nothing for a name nobody knows.
  def self.time_zone_for(identifier)
    identifier = identifier.to_s.strip
    return if identifier.empty? || identifier.length > 64

    zones = ActiveSupport::TimeZone.all
    return identifier if zones.any? { |zone| zone.name == identifier }

    named = TZInfo::Timezone.get(BROWSER_ZONE_NAMES.fetch(identifier, identifier))
    same_place = zones.select { |zone| zone.tzinfo.canonical_identifier == named.canonical_identifier }
    city = named.canonical_identifier.split("/").last.tr("_", " ")
    zone = same_place.find { |candidate| candidate.name == city } || same_place.first
    return zone.name if zone

    same_time = zones.select { |candidate| same_time_all_year?(candidate.tzinfo, named) }
    (same_time.find { |candidate| candidate.name == "UTC" } || same_time.first)&.name
  rescue TZInfo::InvalidTimezoneIdentifier
    nil
  end

  def self.same_time_all_year?(one, other)
    year = Time.current.year
    (1..12).all? { |month| one.utc_offset(Time.utc(year, month, 15)) == other.utc_offset(Time.utc(year, month, 15)) }
  end
  private_class_method :same_time_all_year?

  validates :password, length: { minimum: 8 }, allow_nil: true
  validates :timezone, inclusion: { in: ActiveSupport::TimeZone.all.map(&:name) }, allow_nil: true
  validates :notification_digest, inclusion: { in: NOTIFICATION_DIGEST_OPTIONS }
  validates :notification_level, inclusion: { in: NOTIFICATION_LEVELS }
  validate :acceptable_avatar

  normalizes :email_address, with: ->(e) { e.strip.downcase }

  # Opening what a notification is about reads it: a chat, a card, a document.
  # Notifications keep their subject as GlobalIDs in the event's JSON params;
  # a mention keeps only the page it points at, so it's matched by url.
  def read_notifications_about!(records: [], urls: [], types: [])
    patterns = Array(records).map { |record| %("#{record.to_global_id}") } +
      Array(urls).map { |url| %("url":"#{url}") }
    return if patterns.empty?

    # SQLite only reads sanitize_sql_like's backslashes as escapes when told to
    matches = patterns.map { "noticed_events.params LIKE ? ESCAPE '\\'" }.join(" OR ")
    values = patterns.map { |pattern| "%#{self.class.sanitize_sql_like(pattern)}%" }
    scope = notifications.unread.joins(:event).where(matches, *values)
    scope = scope.where(noticed_events: { type: types }) if types.any?
    read = Noticed::Notification.where(id: scope.select(:id)).update_all(read_at: Time.current)
    return if read.zero?

    # The bell counts what's left, on every page this person has open
    ActionCable.server.broadcast("notifications:#{id}", { type: "unread_count", count: notifications.unread.count })
  end

  # "mono" sets the whole interface in the monospace font; anything else is the app's own
  def choose_typeface(name)
    update!(typeface: name.to_s.presence_in(Theme::TYPEFACES))
    broadcast_theme
  end

  # Every page this person has open takes the new colours and typeface at once
  # (with a theme for light and one for dark, each page asks for its own: only the
  # browser knows which of the two it is)
  def broadcast_theme
    payload = Theme.payload(worn_theme, typeface, scheme: color_scheme) unless theme_follows_system? && color_scheme.nil?
    ActionCable.server.broadcast("notifications:#{id}", { type: "theme", theme: payload }.compact)
  end

  # Unread mail in the inboxes of the user's mail tools, counted like the sidebar counts it
  def unread_mail_count
    Mails::Message.inbox.not_archived.unread.joins(account: :tool).merge(Tool.active).where(mail_accounts: { tool_id: collaborations.select(:tool_id) }).count
  end

  # Whether a notification of this kind (a notifier's class name) reaches this person
  def wants_notification?(kind)
    return true if NOTIFIERS_ALWAYS.include?(kind.to_s)

    case notification_level
    when "nothing" then false
    when "mentions" then NOTIFIERS_FOR_YOU.include?(kind.to_s)
    else true
    end
  end

  def prune_notifications!
    cutoff_id = notifications.order(created_at: :desc, id: :desc)
                             .offset(NOTIFICATION_LIMIT).limit(1).pick(:id)
    return unless cutoff_id

    notifications.where("id <= ?", cutoff_id).delete_all
  end

  def digest_interval
    case notification_digest
    when "1_hour"  then 1.hour
    when "2_hours" then 2.hours
    when "4_hours" then 4.hours
    when "daily"   then 1.day
    end
  end

  def accessible_tools
    Tool.active.joins(:collaborators).where(collaborators: { user_id: id }).distinct
  end

  def recent_tools
    Tool.active.joins(:collaborators)
      .where(collaborators: { user_id: id })
      .order(Arel.sql("collaborators.last_seen_at IS NULL, collaborators.last_seen_at DESC"), Tool.arel_table[:name].asc)
  end

  def deleted_owned_tools
    Tool.deleted.joins(:collaborators).where(collaborators: { user_id: id, role: "owner" }).distinct
  end

  def known_collaborators(excluding_tool: nil)
    my_tool_ids = collaborations.joins(:tool).merge(Tool.active).select(:tool_id)
    scope = User.joins(:collaborations)
      .where(collaborations: { tool_id: my_tool_ids })
      .where.not(id: id)
    if excluding_tool
      scope = scope.where.not(id: excluding_tool.collaborators.select(:user_id))
    end
    scope.group("users.id")
      .order(Arel.sql("COUNT(collaborations.id) DESC"), :first_name, :last_name)
  end

  # Accessible tools in this user's own sidebar order, which lives on their
  # collaborator record so it is theirs alone.
  def sidebar_tools
    Tool.active.joins(:collaborators).where(collaborators: { user_id: id })
        .order(Collaborator.arel_table[:sidebar_position].asc, Tool.arel_table[:id].asc)
  end

  def ungrouped_tools
    grouped_ids = sidebar_groups.joins(:memberships).pluck("sidebar_memberships.tool_id")
    scope = sidebar_tools.includes(:tool_type, :mail_account, :owner)
    grouped_ids.any? ? scope.where.not(id: grouped_ids) : scope
  end

  def sole_owned_shared_tools
    other_owner_tool_ids = Collaborator.owners.where.not(user_id: id).select(:tool_id)
    shared_tool_ids = Collaborator.where.not(user_id: id).select(:tool_id)

    owned_tools.where(id: shared_tool_ids).where.not(id: other_owner_tool_ids).includes(:tool_type, :collaborators).order(:name)
  end

  def sole_owned_shared_collaborator_count(tools = sole_owned_shared_tools)
    tool_ids = tools.map(&:id)
    return 0 if tool_ids.empty?

    Collaborator.where(tool_id: tool_ids).where.not(user_id: id).distinct.count(:user_id)
  end

  # --- Two-factor authentication ---

  RECOVERY_CODE_COUNT = 8
  # Without the letters and digits that are easily taken for one another (i, l, 1, o, 0).
  # Twenty of these are about 99 bits, too many to guess from the stored digests.
  RECOVERY_CODE_CHARACTERS = [ *"a".."z", *"2".."9" ] - %w[i l o]
  # What a secret from before they were encrypted looks like; an encrypted one always has dashes
  READABLE_OTP_SECRET = /\A[A-Z2-7]+=*\z/i

  # Encrypted with a key made from secret_key_base, so a copy of the database makes no codes.
  # One that can't be read (another secret_key_base) counts as none: codes from the app are
  # refused then, and recovery codes still work.
  def otp_secret
    stored = super
    return stored if stored.blank? || stored.match?(READABLE_OTP_SECRET)

    otp_secret_encryptor.decrypt_and_verify(stored)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    nil
  end

  def otp_secret=(secret)
    super(secret.presence && otp_secret_encryptor.encrypt_and_sign(secret))
  end

  # A sign-in waiting for its code: it ends after fifteen minutes, with a new password and with
  # two-factor set up anew, so a kept cookie can't go on trying codes (or keep the account's limit full)
  generates_token_for :two_factor_challenge, expires_in: 15.minutes do
    [ password_salt.last(10), otp_secret && Digest::SHA256.hexdigest(otp_secret).first(10) ]
  end

  def otp
    ROTP::TOTP.new(otp_secret, issuer: Rails.application.config.x.app.name)
  end

  def otp_provisioning_uri
    otp.provisioning_uri(email_address)
  end

  # A code counts once: whoever saw it being typed can't use it again while it is valid
  def verify_otp(code)
    return false if otp_secret.blank?

    used_at = otp.verify(code.to_s.delete(" "), drift_behind: 15, drift_ahead: 15, after: otp_last_used_at)
    return false unless used_at

    # One update that asks again, so of two requests with the same code one gets in. The secret
    # is compared as it is stored: encrypting it again gives another text.
    User.where(id: id, otp_secret: self[:otp_secret]).where("otp_last_used_at IS NULL OR otp_last_used_at < ?", used_at)
      .update_all(otp_last_used_at: used_at) == 1
  end

  def recovery_codes_remaining
    return 0 if otp_recovery_codes.blank?

    JSON.parse(otp_recovery_codes).size
  rescue JSON::ParserError
    0
  end

  def verify_recovery_code(code)
    normalized = normalize_recovery_code(code)
    return false if normalized.empty?

    stored = matching_recovery_code(normalized)
    stored.present? && use_recovery_code(stored)
  end

  def generate_recovery_codes
    plain_codes = RECOVERY_CODE_COUNT.times.map do
      Array.new(5) { SecureRandom.alphanumeric(4, chars: RECOVERY_CODE_CHARACTERS) }.join("-")
    end
    hashed = plain_codes.map { |c| recovery_code_digest(normalize_recovery_code(c)) }
    update_column(:otp_recovery_codes, hashed.to_json)
    plain_codes
  end

  private

  def otp_secret_encryptor
    ActiveSupport::MessageEncryptor.new(Rails.application.key_generator.generate_key("users/otp_secret", 32))
  end

  def normalize_recovery_code(code)
    code.to_s.downcase.gsub(/[\s-]/, "")
  end

  # The older codes are bcrypt's and slow to compare, so that is done before the lock,
  # which holds up everybody's writes
  def matching_recovery_code(normalized)
    return if otp_recovery_codes.blank?

    digest = recovery_code_digest(normalized)
    JSON.parse(otp_recovery_codes).find do |stored|
      if stored.start_with?("$2a$", "$2b$", "$2y$")
        BCrypt::Password.new(stored) == normalized
      else
        ActiveSupport::SecurityUtils.secure_compare(stored, digest)
      end
    end
  end

  # Whether it was still there to use: another request may have been first
  def use_recovery_code(stored)
    with_lock do
      codes = JSON.parse(otp_recovery_codes.presence || "[]")
      next false unless codes.delete(stored)

      update_column(:otp_recovery_codes, codes.to_json)
    end
  end

  def recovery_code_digest(code)
    OpenSSL::Digest::SHA256.hexdigest(code)
  end

  def end_connections
    access_tokens.connections.destroy_all
    push_subscriptions.delete_all unless saved_change_to_mcp_enabled? && !saved_change_to_password_digest?
  end

  def hand_over_co_owned_tools
    owned_tools.find_each do |tool|
      successor = tool.collaborators.owners.where.not(user_id: id).order(:created_at, :id).first
      tool.update_column(:owner_id, successor.user_id) if successor
    end
  end

  def acceptable_avatar
    return unless avatar.attached?
    unless avatar.content_type.in?(%w[image/png image/jpeg image/gif image/webp])
      errors.add(:avatar, _("must be an image (PNG, JPEG, GIF, or WebP)"))
    end
    if avatar.byte_size > 5.megabytes
      errors.add(:avatar, _("must be less than 5MB"))
    end
  end
end
