# frozen_string_literal: true

require "test_helper"

class Mcp::ServerTest < ActiveSupport::TestCase
  test "a client that closed its stream is no error, anything else the SDK reports is" do
    reporter = Mcp::Server.instance.configuration.exception_reporter
    timeout = MCP::Server::Transports::StreamableHTTPTransport::StreamWriteTimeoutError

    [ Errno::EPIPE.new, Errno::ECONNRESET.new, IOError.new("closed stream"), timeout.new("too slow") ].each do |error|
      assert_no_error_reported { reporter.call(error, { session_id: "1", error: "Stream closed" }) }
    end
    assert_error_reported(ArgumentError) { reporter.call(ArgumentError.new("wrong"), {}) }
    assert_error_reported(Errno::ENOSPC) { reporter.call(Errno::ENOSPC.new, {}) }
  end
end
