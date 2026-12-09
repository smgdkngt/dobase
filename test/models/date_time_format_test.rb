# frozen_string_literal: true

require "test_helper"

class DateTimeFormatTest < ActiveSupport::TestCase
  test "an American English browser gets the 12-hour clock and the month first" do
    format = DateTimeFormat.new(browser_locale: "en-US")

    assert_equal "12", format.clock("en")
    assert_equal "month_day", format.date_order("en")
  end

  test "every other browser gets the 24-hour clock and the day first" do
    %w[en-GB en-AU nl-NL de fr-CA].each do |language|
      format = DateTimeFormat.new(browser_locale: language)

      assert_equal "24", format.clock("en"), language
      assert_equal "day_month", format.date_order("en"), language
    end
  end

  test "the cookie the page sets wins over what the request says" do
    format = DateTimeFormat.new(browser_locale: "en-GB", accept_language: "en-US,en;q=0.9")

    assert_equal "24", format.clock("en")
  end

  test "without the cookie the first language of the request decides" do
    assert_equal "12", DateTimeFormat.new(accept_language: "en-US,en;q=0.9,nl;q=0.8").clock("en")
    assert_equal "24", DateTimeFormat.new(accept_language: "nl-NL,en-US;q=0.9").clock("en")
    assert_equal "24", DateTimeFormat.new.clock("en")
  end

  test "a plain en is American only when the request names en-US" do
    assert_equal "12", DateTimeFormat.new(browser_locale: "en", accept_language: "en,en-US;q=0.9").clock("en")
    assert_equal "24", DateTimeFormat.new(browser_locale: "en", accept_language: "en,en-GB;q=0.9").clock("en")
    assert_equal "24", DateTimeFormat.new(accept_language: "en").clock("en")
  end

  test "a choice wins over the browser" do
    format = DateTimeFormat.new(clock: "24", date_order: "day_month", browser_locale: "en-US")

    assert_equal "24", format.clock("en")
    assert_equal "day_month", format.date_order("en")
    assert_equal "12", format.automatic_clock("en")
  end

  test "another language keeps its own formats unless a clock was chosen" do
    assert_nil DateTimeFormat.new(browser_locale: "en-US").clock("nl")
    assert_nil DateTimeFormat.new(browser_locale: "en-GB").date_order("fa")
    assert_equal "12", DateTimeFormat.new(clock: "12").clock("nl")
  end

  test "an unknown value is automatic" do
    format = DateTimeFormat.new(clock: "13", date_order: "sideways", browser_locale: "en-US")

    assert_equal "12", format.clock("en")
    assert_equal "month_day", format.date_order("en")
  end

  test "a person's choices" do
    user = users(:one)
    user.update!(clock: "12", date_order: "")

    format = DateTimeFormat.for(user, browser_locale: "nl-NL")
    assert_equal "12", format.clock("en")
    assert_equal "day_month", format.date_order("en")
    assert_nil user.date_order
  end

  test "a person can't choose another clock" do
    user = users(:one)
    user.clock = "13"

    assert_not user.valid?
    assert user.errors[:clock].any?
  end
end
