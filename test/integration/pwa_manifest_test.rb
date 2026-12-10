# frozen_string_literal: true

require "test_helper"

class PwaManifestTest < ActionDispatch::IntegrationTest
  test "manifest exposes dobase_clients without signing in" do
    expected = YAML.load_file(Rails.root.join("config/clients.yml"))

    get pwa_manifest_path(format: :json)
    assert_response :success
    assert_equal expected["cli"].to_s, response.parsed_body.dig("dobase_clients", "cli")
    assert_equal expected["electron"].to_i, response.parsed_body.dig("dobase_clients", "electron")
    assert_match(/\A\d{4}\.\d{2}\.\d{2}(\.\d+)?\z/, response.parsed_body.dig("dobase_clients", "cli"))
    assert_kind_of Integer, response.parsed_body.dig("dobase_clients", "electron")
  end

  test "manifest works at /manifest without format extension" do
    get pwa_manifest_path
    assert_response :success
    parsed = JSON.parse(response.body)
    assert_equal Rails.application.config.x.clients, parsed["dobase_clients"]
  end
end
