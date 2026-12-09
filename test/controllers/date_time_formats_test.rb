# frozen_string_literal: true

require "test_helper"

class DateTimeFormatsTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @user.update!(locale: "en", timezone: "UTC")
    sign_in_as @user
  end

  test "an American English browser gets the 12-hour clock and the month first" do
    get edit_profile_path, headers: { "Accept-Language" => "en-US,en;q=0.9" }

    assert_response :success
    assert_equal({ "clock" => "12", "date_order" => "month_day" }, page_formats)
    assert_select "select#user_clock option[value='']", text: "Automatic (7:46 PM)"
    assert_select "select#user_date_order option[value='day_month']", text: /\A\d+ \w{3} \d{4}\z/
  end

  test "any other browser gets the 24-hour clock and the day first" do
    get edit_profile_path, headers: { "Accept-Language" => "en-GB,en;q=0.9" }

    assert_equal({ "clock" => "24", "date_order" => "day_month" }, page_formats)
    assert_select "select#user_clock option[value='']", text: "Automatic (19:46)"
  end

  test "the browser's own language, which the page keeps in a cookie, wins over the request's" do
    cookies[:browser_locale] = "en-US"

    get edit_profile_path, headers: { "Accept-Language" => "nl-NL" }

    assert_equal({ "clock" => "12", "date_order" => "month_day" }, page_formats)
  end

  test "a chosen clock and order win over the browser" do
    @user.update!(clock: "24", date_order: "day_month")

    get edit_profile_path, headers: { "Accept-Language" => "en-US" }

    assert_equal({ "clock" => "24", "date_order" => "day_month" }, page_formats)
    assert_select "select#user_clock option[selected][value='24']"
  end

  test "another language keeps its own formats, and has no order to choose" do
    @user.update!(locale: "nl")

    get edit_profile_path, headers: { "Accept-Language" => "en-US" }

    assert_equal({}, page_formats)
    assert_select "select#user_clock"
    assert_select "select#user_date_order", count: 0
  end

  test "the profile form saves the choice, and automatic again" do
    patch profile_path, params: { tab: "profile", user: { clock: "12", date_order: "day_month" } }
    assert_redirected_to edit_profile_path(tab: "profile")
    assert_equal [ "12", "day_month" ], [ @user.reload.clock, @user.date_order ]

    patch profile_path, params: { tab: "profile", user: { clock: "", date_order: "" } }
    assert_equal [ nil, nil ], [ @user.reload.clock, @user.date_order ]
  end

  test "the profile form refuses another clock" do
    patch profile_path, params: { tab: "profile", user: { clock: "13" } }

    assert_response :unprocessable_entity
    assert_nil @user.reload.clock
  end

  test "a page shows times on the chosen clock" do
    @user.update!(clock: "24")
    message = mails_messages(:inbox_unread)
    message.update_columns(sent_at: Time.zone.now.change(hour: 19, min: 46))

    get tool_mails_path(message.account.tool), headers: { "Accept-Language" => "en-US" }

    assert_response :success
    assert_includes response.body, "19:46"
    assert_not_includes response.body, "7:46 PM"
  end

  private

  def page_formats
    JSON.parse(css_select("meta[name='date-time-format']").first["content"])
  end
end
