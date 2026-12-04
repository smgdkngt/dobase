# frozen_string_literal: true

require "application_system_test_case"

class OauthDeviceLoginTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @client = Oauth::Client.register(name: "dobase CLI", redirect_uris: [ "http://127.0.0.1/" ])
    sign_in_as(@user)
  end

  test "device login confirmation defaults to posting as the person with agent as an option" do
    device, = Oauth::DeviceCode.issue(@client)

    visit new_oauth_device_path(user_code: device.user_code)

    assert_text "Connect dobase CLI"
    assert_equal "false", find("select[name=agent]").value

    click_button "Allow"

    assert_text "Connected"
    device.reload
    assert_equal @user, device.user
    assert_equal "write", device.permission
    assert_not device.agent
  end

  test "device login confirmation can still be approved as an agent" do
    device, = Oauth::DeviceCode.issue(@client)

    visit new_oauth_device_path(user_code: device.user_code)

    select "#{@client.name} for #{@user.first_name}", from: "agent"
    click_button "Allow"

    assert_text "Connected"
    assert device.reload.agent
  end

  test "device login confirmation preselects agent when requested and lets the person change it" do
    device, = Oauth::DeviceCode.issue(@client, agent: true)

    visit new_oauth_device_path(user_code: device.user_code)

    assert_equal "true", find("select[name=agent]").value

    select "#{@user.name}, via #{@client.name}", from: "agent"
    click_button "Allow"

    assert_text "Connected"
    assert_not device.reload.agent
  end
end
