# frozen_string_literal: true

module BoardsHelper
  include Translation::Methods

  # A card's colours, as CSS values built on the --color-card-* tokens of tokens.css.
  # Those are fixed: a colour is picked to know a card by, so no theme recolours it.
  # They're kept here rather than in Tailwind classes, which its build would purge for
  # colours only named in the database.
  CARD_COLORS = %w[red orange yellow green blue purple].index_with do |name|
    hue = "var(--color-card-#{name})"
    {
      fill: hue,
      text: "var(--color-card-#{name}-text)",
      bg_light: "color-mix(in srgb, #{hue} 14%, transparent)",
      ring: "color-mix(in srgb, #{hue} 40%, transparent)"
    }
  end.freeze

  def card_sheet_key(tool)
    asked = request.headers["Turbo-Frame"].to_s[/\Acard-detail-content-(#{tool.id}(?:-tile-[a-z0-9]+)?)\z/, 1]
    asked || [ tool.id, tile_frame ].compact.join("-")
  end

  def card_frame_id(tool)
    "card-detail-content-#{card_sheet_key(tool)}"
  end

  def card_dialog_id(tool)
    "card-detail-modal-#{card_sheet_key(tool)}"
  end

  def card_menu_id(tool, card, name)
    "card-#{card.id}-#{name}-menu-#{card_sheet_key(tool)}"
  end

  ACTIVITY_ICONS = {
    "created" => "plus",
    "moved" => "arrow-right",
    "archived" => "archive",
    "unarchived" => "archive-restore",
    "assigned" => "user",
    "unassigned" => "user"
  }.freeze

  def card_colors
    CARD_COLORS
  end

  def card_color(card)
    CARD_COLORS[card.color]
  end

  def card_activity_icon(activity)
    ACTIVITY_ICONS.fetch(activity.kind, "circle")
  end

  def card_activity_text(activity)
    actor = tag.span(activity.user.name, class: "font-medium text-text-secondary") if activity.user
    detail = tag.span(activity.detail, class: "font-medium text-text-secondary") if activity.detail.present?

    case activity.kind
    when "created"
      if actor && detail
        _("%{name} created this card in %{column}", name: actor, column: detail)
      elsif actor
        _("%{name} created this card", name: actor)
      elsif detail
        _("Created in %{column}", column: detail)
      else
        _("Created")
      end
    when "moved"
      if actor && detail
        _("%{name} moved this to %{column}", name: actor, column: detail)
      elsif detail
        _("Moved to %{column}", column: detail)
      else
        _("Moved")
      end
    when "archived"
      actor ? _("%{name} archived this card", name: actor) : _("Archived")
    when "unarchived"
      actor ? _("%{name} restored this card", name: actor) : _("Restored")
    when "assigned"
      if actor && detail
        _("%{name} assigned this to %{assignee}", name: actor, assignee: detail)
      elsif detail
        _("Assigned to %{assignee}", assignee: detail)
      else
        _("Assigned")
      end
    when "unassigned"
      actor ? _("%{name} unassigned this card", name: actor) : _("Unassigned")
    end
  end
end
