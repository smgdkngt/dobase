# frozen_string_literal: true

require "test_helper"

class TranslationFormatsTest < ActiveSupport::TestCase
  setup do
    @evening = Time.utc(2026, 12, 8, 19, 46)
    @morning = Time.utc(2026, 12, 8, 7, 5)
    @day = Date.new(2026, 12, 8)
  end

  test "English on its own is American" do
    assert_equal "7:46 PM", Translation.localize(@evening, :clock)
    assert_equal "Dec 8, 2026", Translation.localize(@day, :day_and_year)
  end

  test "English on the 24-hour clock" do
    Translation.with_formats(clock: "24") do
      assert_equal "19:46", Translation.localize(@evening, :clock)
      assert_equal "07:05", Translation.localize(@morning, :clock)
      assert_equal "19:46", Translation.localize(@evening, :clock_without_period)
      assert_equal "19:00", Translation.localize(@evening.change(min: 0), :hour)
    end
  end

  test "English with the day first" do
    Translation.with_formats(date_order: "day_month") do
      assert_equal "8 Dec", Translation.localize(@day, :day)
      assert_equal "8 Dec 2026", Translation.localize(@day, :day_and_year)
      assert_equal "Tuesday 8 December 2026", Translation.localize(@day, :long_day)
      assert_equal "December 2026", Translation.localize(@day, :month_and_year)
    end
  end

  test "English with the month first and the 12-hour clock chosen" do
    Translation.with_formats(clock: "12", date_order: "month_day") do
      assert_equal "7:46 PM", Translation.localize(@evening, :clock)
      assert_equal "Dec 8, 2026", Translation.localize(@day, :day_and_year)
    end
  end

  test "the formats are put back afterwards" do
    Translation.with_formats(clock: "24") { Translation.localize(@evening, :clock) }

    assert_equal "7:46 PM", Translation.localize(@evening, :clock)
  end

  test "Persian keeps its own 24-hour clock and its own order" do
    I18n.with_locale(:fa) do
      own = Translation.localize(@evening, :clock)
      day = Translation.localize(@day, :day_and_year)

      Translation.with_formats(clock: "24", date_order: "month_day") do
        assert_equal own, Translation.localize(@evening, :clock)
        assert_equal day, Translation.localize(@day, :day_and_year)
      end
      assert_equal "۱۹:۴۶", own
    end
  end

  test "Persian on a 12-hour clock someone chose" do
    I18n.with_locale(:fa) do
      Translation.with_formats(clock: "12") do
        assert_equal "۷:۴۶ ب.ظ.", Translation.localize(@evening, :clock)
      end
    end
  end

  test "a language on a 12-hour clock goes to 24 hours when that was chosen" do
    I18n.with_locale(:hi) do
      assert_match(/\A7:46 /, Translation.localize(@evening, :clock))

      Translation.with_formats(clock: "24") do
        assert_equal "19:46", Translation.localize(@evening, :clock)
      end
    end
  end

  test "Dutch keeps its own day order whatever was chosen" do
    I18n.with_locale(:nl) do
      Translation.with_formats(date_order: "month_day") do
        assert_equal "8 dec 2026", Translation.localize(@day, :day_and_year)
      end
    end
  end

  test "no view or helper writes a date with strftime" do
    files = Dir[Rails.root.join("app/{views,helpers,components}/**/*.{erb,rb}")]
    offenders = files.select { |file| File.read(file).match?(/\.strftime\(|\.to_fs\(:(long|short)|\.to_formatted_s\(/) }

    assert_empty offenders.map { |file| file.delete_prefix("#{Rails.root}/") }
  end
end
