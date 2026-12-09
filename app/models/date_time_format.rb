# frozen_string_literal: true

class DateTimeFormat
  CLOCKS = %w[12 24].freeze
  DATE_ORDERS = %w[day_month month_day].freeze

  attr_reader :chosen_clock, :chosen_date_order

  def initialize(clock: nil, date_order: nil, browser_locale: nil, accept_language: nil)
    @chosen_clock = clock.to_s.presence_in(CLOCKS)
    @chosen_date_order = date_order.to_s.presence_in(DATE_ORDERS)
    @browser_locale = browser_locale.to_s.strip
    @accept_language = accept_language.to_s
  end

  def self.for(user, browser_locale: nil, accept_language: nil)
    new(clock: user&.clock, date_order: user&.date_order, browser_locale: browser_locale, accept_language: accept_language)
  end

  def american?
    language, region = tag_parts(browser_language)
    return false unless language == "en"

    region ? region == "us" : accepted_tags.any? { |tag| tag_parts(tag) == [ "en", "us" ] }
  end

  def automatic_clock(locale = I18n.locale)
    (american? ? "12" : "24") if english?(locale)
  end

  def automatic_date_order(locale = I18n.locale)
    (american? ? "month_day" : "day_month") if english?(locale)
  end

  def clock(locale = I18n.locale) = chosen_clock || automatic_clock(locale)

  def date_order(locale = I18n.locale) = chosen_date_order || automatic_date_order(locale)

  def use(locale = I18n.locale, &block)
    Translation.with_formats(clock: clock(locale), date_order: date_order(locale), &block)
  end

  private

  def english?(locale) = locale.to_s == "en"

  def browser_language
    @browser_locale.presence || accepted_tags.first
  end

  def accepted_tags
    @accepted_tags ||= @accept_language.split(",").filter_map { |part| part.split(";").first.to_s.strip.presence }
  end

  def tag_parts(tag)
    language, region = tag.to_s.downcase.split(/[-_]/)
    [ language, region.presence ]
  end
end
