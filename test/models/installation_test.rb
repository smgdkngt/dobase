# frozen_string_literal: true

require "test_helper"

class InstallationTest < ActiveSupport::TestCase
  test "open_registration? is false by default" do
    with_env("OPEN_REGISTRATION", nil) do
      assert_not Installation.open_registration?
    end
  end

  test "open_registration? falls back to OPEN_REGISTRATION env var when unset in database" do
    with_env("OPEN_REGISTRATION", "true") do
      assert Installation.open_registration?
    end
  end

  test "set_open_registration! overrides the environment variable" do
    with_env("OPEN_REGISTRATION", nil) do
      Installation.set_open_registration!(true)
      assert Installation.open_registration?
    end

    with_env("OPEN_REGISTRATION", "true") do
      Installation.set_open_registration!(false)
      assert_not Installation.open_registration?
    end
  end

  test "set_open_registration! keeps a single installation record" do
    Installation.set_open_registration!(true)
    Installation.set_open_registration!(false)

    assert_equal 1, Installation.count
  end

  private

  def with_env(key, value)
    previous = ENV[key]
    value.nil? ? ENV.delete(key) : ENV[key] = value
    yield
  ensure
    previous.nil? ? ENV.delete(key) : ENV[key] = previous
  end
end
