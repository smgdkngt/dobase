module ApplicationHelper
  include Translation::Methods

  def app_name = Rails.application.config.x.app.name
  def app_logo_path = Rails.application.config.x.app.logo_path
  def dobase_clients = Rails.application.config.x.clients
  def web_push_enabled? = PushNotifications.configured?
  def vapid_public_key = PushNotifications.public_key

  # Who wrote something, once they may have deleted their account
  def author_name(user) = user&.name || _("Former member")

  # The name a message or comment goes by: its agent's, or its author's
  def poster_name(record) = record.agent? ? record.via : author_name(record.user)

  # An iPhone zooms the page in when a field with text under 16px takes focus, and leaves
  # it zoomed. A maximum scale stops that there, and people can still pinch to zoom; other
  # browsers take pinch zoom away for it, so only the iPhone gets one.
  def viewport_content
    content = "width=device-width,initial-scale=1,viewport-fit=cover"
    request.user_agent.to_s.match?(/iPhone|iPod/) ? "#{content},maximum-scale=1" : content
  end

  # The theme a page is drawn in, or nil for the app's own look: the signed-in
  # person's, or on a page nobody is signed in on (signing in, a shared link) the
  # one this browser last had.
  def current_theme
    return @current_theme if defined?(@current_theme)

    @current_theme = Current.user ? Current.user.worn_theme(browser_scheme) : Theme.for(remembered_appearance["name"], remembered_appearance["colors"])
  end

  def current_color_scheme
    (Current.user ? Current.user.color_scheme : remembered_appearance["scheme"]).presence_in(Theme::SCHEMES)
  end

  def current_theme_payload = Theme.payload(current_theme, current_typeface, scheme: current_color_scheme)

  # "mono" when the interface is set in the monospace font, by the same rule
  def current_typeface
    (Current.user ? Current.user.typeface : remembered_appearance["typeface"]).presence_in(Theme::TYPEFACES)
  end

  def remembered_appearance
    @remembered_appearance ||= begin
      remembered = JSON.parse(cookies.signed[:theme].to_s)
      remembered.is_a?(Hash) ? remembered : {}
    rescue JSON::ParserError
      {}
    end
  end

  # Says which theme and typeface a page is in; services/theme.js compares it
  def theme_version = current_theme_payload[:version]

  def language_attributes = { lang: I18n.locale, dir: Translation.direction }

  def words(**texts)
    texts.to_h { |attribute, text| [ attribute.to_s.dasherize, Array(text) ] }.to_json
  end

  # What <html> wears for them; a change later on goes through services/theme.js
  def theme_attributes
    theme = current_theme
    # (follows the system: services/theme.js asks again when that goes light or dark)
    follows = Current.user&.theme_follows_system? && current_color_scheme.nil?
    data = { theme_version: theme_version, typeface: current_typeface, theme_follows_system: follows || nil }.compact
    return { data: data.merge(theme_mode: current_color_scheme).compact } unless theme

    { style: theme.style, data: data.merge(theme: theme.name, theme_mode: theme.mode) }
  end

  # The keys that move tiles around in the workspace go with Alt, and on a Mac with
  # Control and Option: Option alone types letters there, and moves by word. A
  # browser can pick another pair (services/workspace_keys.js keeps it in a cookie).
  # workspace_key("M") is "Ctrl+Opt+M" or "Alt+M".
  #
  # Keys are written in words on a Mac too. The signs for them (⌃ ⌥ ⌘) are on Apple's
  # own keyboards and on few others, and two of them are easily taken for each other.
  WORKSPACE_MODIFIERS = {
    mac: { "ctrl-alt" => [ "Ctrl+Opt", "Control + Option" ], "ctrl-meta" => [ "Ctrl+Cmd", "Control + Command" ], "alt-meta" => [ "Opt+Cmd", "Option + Command" ] },
    other: { "alt" => [ "Alt", "Alt" ], "ctrl-alt" => [ "Ctrl+Alt", "Ctrl + Alt" ] }
  }.freeze

  def workspace_modifiers = WORKSPACE_MODIFIERS[mac? ? :mac : :other]

  # The one this browser chose, or the first
  def workspace_modifier
    cookies[:workspace_keys].presence_in(workspace_modifiers.keys) || workspace_modifiers.keys.first
  end

  def workspace_key(key, shift: false)
    [ workspace_modifiers[workspace_modifier].first, ("Shift" if shift), key ].compact.join("+")
  end

  # A key that goes with Command on a Mac and with Control elsewhere: mod_key("K")
  def mod_key(key, shift: false)
    [ mac? ? "Cmd" : "Ctrl", ("Shift" if shift), key ].compact.join("+")
  end

  # The launcher's key as this keyboard has it
  def launcher_key = mod_key("K")

  def tool_visits
    @tool_visits ||= current_user.collaborations.joins(:tool).merge(Tool.active).where.not(last_seen_at: nil).order(last_seen_at: :desc).pluck(:tool_id, :last_seen_at)
  end

  def recently_visited_tools(limit, except: nil)
    ids = tool_visits.map(&:first).without(except&.id).first(limit)
    current_user.accessible_tools.includes(:tool_type, :owner).where(id: ids).index_by(&:id).values_at(*ids).compact
  end

  def format_hotkey_label(hotkey)
    first = hotkey.to_s.split(/(?<!\+),/).first.to_s.strip
    return if first.blank?

    first
      .gsub(/\bMod\+/i, mac? ? "Cmd+" : "Ctrl+")
      .gsub("ArrowLeft", "←")
      .gsub("ArrowRight", "→")
      .gsub("ArrowUp", "↑")
      .gsub("ArrowDown", "↓")
  end

  def mac?
    request.user_agent.to_s.match?(/Macintosh|Mac OS X/)
  end

  # What this page says (its flash), for workspace_gate.js to take along when it sends
  # the window elsewhere before the page is drawn: [kind, message] pairs, as services/flash
  # shows them. Nil when there is nothing to say.
  def flash_to_carry
    messages = flash.filter_map do |type, message|
      kind = { "notice" => "notice", "success" => "notice", "alert" => "alert", "error" => "alert", "warning" => "alert" }[type.to_s]
      [ kind, message.to_s ] if kind && message.present?
    end
    messages.to_json if messages.any?
  end

  def absolute_url(path)
    return path if path.start_with?("http")
    "#{root_url.chomp('/')}#{path}"
  end

  # The label hue (tokens.css) each tool type is drawn in
  TOOL_TYPE_HUES = {
    "mail" => "red", "calendar" => "orange", "boards" => "yellow", "files" => "green",
    "docs" => "blue", "chat" => "purple", "todos" => "pink", "room" => "cyan"
  }.freeze

  def tool_type_color(tool_type)
    hue = TOOL_TYPE_HUES[tool_type.slug]
    hue ? "var(--color-label-#{hue})" : "var(--color-text-tertiary)"
  end

  def tool_type_description(tool_type)
    tool_type.human_description
  end

  def browser_name(user_agent)
    return _("Unknown browser") if user_agent.blank?

    case user_agent
    when /Edg\//i then "Microsoft Edge"
    when /Opera|OPR\//i then "Opera"
    when /Chrome\//i then "Google Chrome"
    when /Firefox\//i then "Mozilla Firefox"
    when /Safari\//i then "Safari"
    else _("Unknown browser")
    end
  end

  def platform_name(user_agent)
    return if user_agent.blank?

    case user_agent
    when /iPhone|iPod/i then "iPhone"
    when /iPad/i then "iPad"
    when /Android/i then "Android"
    when /CrOS/i then "ChromeOS"
    when /Windows/i then "Windows"
    when /Macintosh|Mac OS X/i then "macOS"
    when /Linux/i then "Linux"
    end
  end

  def session_device_label(user_agent)
    browser = browser_name(user_agent)
    platform = platform_name(user_agent)
    platform ? _("%{browser} on %{platform}", browser: browser, platform: platform) : browser
  end

  def device_icon(user_agent)
    return "monitor" if user_agent.blank?

    case user_agent
    when /iPhone|iPod|Android.*Mobile|Mobile/i then "smartphone"
    when /iPad|Tablet/i then "tablet"
    else "monitor"
    end
  end

  # Makes every link in sanitized HTML open in a new tab. The links are found by
  # parsing it: the sanitizer leaves < and > alone inside an attribute, so a
  # title can hold text that looks like a tag, and a search through the string
  # would write into it and break out of its quotes.
  def externalize_links(html, rel: "noopener")
    return html if html.blank?

    fragment = Nokogiri::HTML5.fragment(html.to_s)
    fragment.css("a").each do |link|
      link["target"] = "_blank"
      link["rel"] = rel
    end
    fragment.to_html.html_safe
  end

  # Returns attribution text like "Created by Alice · Edited by Bob"
  # Only includes names that differ from current_user.
  def attribution_text(record)
    parts = []

    created = record.created_by
    updated = record.updated_by
    created_date = format_date(record.created_at) if record.created_at
    updated_date = format_date(record.updated_at) if record.updated_at && record.created_at && (record.updated_at - record.created_at) >= 1.minute

    if created && created != current_user
      parts << (created_date ? _("Created by %{name}, %{date}", name: created.name, date: created_date) : _("Created by %{name}", name: created.name))
    elsif created_date
      parts << _("Created %{date}", date: created_date)
    end

    if updated && updated != current_user && updated != created
      parts << (updated_date ? _("Edited by %{name}, %{date}", name: updated.name, date: updated_date) : _("Edited by %{name}", name: updated.name))
    elsif updated_date && updated_date != created_date
      parts << _("Updated %{date}", date: updated_date)
    end

    parts.join(" · ").presence
  end

  # What a tool page needs to say who is here: the tool to listen to, and which
  # of the faces is your own. Everything else about a person comes from the
  # server over the channel, never from the page.
  def presence_attributes
    {
      data: {
        controller: "presence",
        presence_tool_id_value: @tool.id,
        presence_user_id_value: Current.user&.id,
        presence_context_value: @presence_context
      }.compact
    }
  end

  # The pages that draw themselves again when something in their tool changes
  # (live_controller.js): the ones that show what is in a tool. The others show what
  # is new in their own way (chat, a document that is open) or are a form: a mail that
  # is being written is `tools/mails#new`, and never drawn again under its writer.
  LIVE_PAGES = %w[
    tools/boards#show tools/todos#show tools/files#show tools/files/trashes#show
    tools/docs#show tools/docs/documents#show tools/docs/trashes#show tools/calendars#show
    tools/mails#index tools/mails#show tools/mails/boards#show
  ].freeze

  # What <main> carries on every page: the arrow keys go through whatever the page
  # marks as an item (arrow_keys_controller.js), and on a tool's page people see each
  # other there, and what any of them changes.
  def main_attributes
    data = @tool&.persisted? ? presence_attributes[:data] : {}
    # The mail board drawn around a reply (a reply in its panel, reloaded) is the board:
    # the reply marks itself busy, so nothing is drawn while it is open.
    live = "live" if data.any? && ("#{controller_path}##{action_name}".in?(LIVE_PAGES) || (@from_board && @composing))
    # What had changed last when this page was drawn, for the changes made before it listens
    data = data.merge(presence_drawn_value: @change_mark.to_s) if live
    { data: data.merge(controller: [ data[:controller], live, "arrow-keys" ].compact.join(" "), arrow_keys_main_value: true) }
  end

  # The colour beside someone's name where several people work in one place: a
  # caret in a document today. Keyed off the id, so it is the same colour for
  # everyone looking, and the same one tomorrow.
  COLLABORATOR_COLORS = %w[#e5484d #d6409f #8e4ec6 #3e63dd #0091ff #12a594 #46a758 #f76b15].freeze

  def user_color(user)
    COLLABORATOR_COLORS[user.id % COLLABORATOR_COLORS.size]
  end
end
