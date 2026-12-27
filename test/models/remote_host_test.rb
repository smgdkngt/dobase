# frozen_string_literal: true

require "test_helper"

class RemoteHostTest < ActiveSupport::TestCase
  test "public servers are fine" do
    assert_equal "imap.example.com", RemoteHost.verify!("imap.example.com")
    assert_equal "93.184.216.34", RemoteHost.verify!("93.184.216.34")
  end

  test "local addresses are refused" do
    %w[127.0.0.1 localhost 0.0.0.0 169.254.169.254 ::1 [::1] ::ffff:127.0.0.1 fe80::1].each do |host|
      error = assert_raises(RemoteHost::Forbidden, host) { RemoteHost.verify!(host) }
      assert_match "local address", error.message
    end
  end

  test "private networks are refused unless allowed" do
    %w[10.0.0.5 172.20.0.3 192.168.1.10 100.100.1.1 fd00::1].each do |host|
      error = assert_raises(RemoteHost::Forbidden, host) { RemoteHost.verify!(host) }
      assert_match "ALLOW_PRIVATE_NETWORK_HOSTS=true", error.message
    end

    with_env("ALLOW_PRIVATE_NETWORK_HOSTS" => "true") do
      assert_equal "192.168.1.10", RemoteHost.verify!("192.168.1.10")
      assert_raises(RemoteHost::Forbidden) { RemoteHost.verify!("127.0.0.1") }
    end
  end

  test "a name that resolves to a private address is refused" do
    assert_raises(RemoteHost::Forbidden) { RemoteHost.verify!("mail.internal") }
  end

  test "a name that doesn't resolve or is missing is refused" do
    assert_match "could not be found", assert_raises(RemoteHost::Forbidden) { RemoteHost.verify!("nowhere.invalid") }.message
    assert_raises(RemoteHost::Forbidden) { RemoteHost.verify!("") }
  end

  test "a name server that doesn't answer this time is told apart from a name that doesn't exist" do
    with_failing_lookup(Socket::EAI_AGAIN) do
      error = assert_raises(RemoteHost::LookupFailed) { RemoteHost.verify!("mail.example.com") }
      assert_match "Temporary failure in name resolution", error.message
    end

    with_failing_lookup(Socket::EAI_NONAME) do
      error = assert_raises(RemoteHost::Forbidden) { RemoteHost.verify!("mail.example.com") }
      assert_not_kind_of RemoteHost::LookupFailed, error
    end
  end

  test "the addresses to connect to are the ones that were checked, and in development the name" do
    assert_equal [ "203.0.113.10" ], RemoteHost.addresses!("mail.example.com")
    assert_equal [ "fd00::1" ], with_env("ALLOW_PRIVATE_NETWORK_HOSTS" => "true") { RemoteHost.addresses!("[fd00::1]") }

    environment = Rails.env
    Rails.env = "development"
    assert_equal [ "localhost" ], RemoteHost.addresses!("localhost")
  ensure
    Rails.env = environment if environment
  end

  test "addresses are tried in turn, IPv4 first, until one takes the connection" do
    tried = []
    connection = RemoteHost.first_to_connect([ "2001:db8::1", "203.0.113.1", "203.0.113.2" ], timeout: 10) do |address, _seconds|
      tried << address
      raise Errno::ENETUNREACH if tried.size < 3
      :connected
    end

    assert_equal :connected, connection
    assert_equal [ "203.0.113.1", "203.0.113.2", "2001:db8::1" ], tried
  end

  test "the addresses share the time there is" do
    clock = RemoteHost.method(:now)
    time = 0
    RemoteHost.define_singleton_method(:now) { time }

    given = []
    assert_raises(Net::OpenTimeout) do
      RemoteHost.first_to_connect([ "203.0.113.1", "203.0.113.2", "203.0.113.3" ], timeout: 20) do |_address, seconds|
        given << seconds
        time += seconds
        raise Net::OpenTimeout
      end
    end
    assert_equal [ 10, 5, 5 ], given
    assert_equal 20, RemoteHost.first_to_connect([ "203.0.113.1" ], timeout: 20) { |_address, seconds| seconds }
  ensure
    RemoteHost.define_singleton_method(:now, clock)
  end

  test "when no address answers, the first one says why" do
    error = assert_raises(SystemCallError) do
      RemoteHost.first_to_connect([ "2001:db8::1", "203.0.113.1" ], timeout: 10) do |address, _seconds|
        raise address.include?(":") ? Errno::EADDRNOTAVAIL : Errno::ECONNREFUSED
      end
    end
    assert_kind_of Errno::ECONNREFUSED, error
  end

  test "a certificate that is refused isn't a reason to try another address" do
    tried = 0
    assert_raises(OpenSSL::SSL::SSLError) do
      RemoteHost.first_to_connect([ "203.0.113.1", "203.0.113.2" ], timeout: 10) { tried += 1; raise OpenSSL::SSL::SSLError }
    end
    assert_equal 1, tried
  end

  private

  def with_failing_lookup(code)
    error = Socket::ResolutionError.new("getaddrinfo: Temporary failure in name resolution")
    error.define_singleton_method(:error_code) { code }
    resolver = RemoteHost.resolver
    RemoteHost.resolver = ->(_host) { raise error }
    yield
  ensure
    RemoteHost.resolver = resolver
  end

  def with_env(values)
    previous = values.keys.to_h { |key| [ key, ENV[key] ] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end
end
