# frozen_string_literal: true

require "test_helper"
require "tempfile"
require "webmock/minitest"
require_relative "../test_helpers/tls_server_helper"

# Real connections to a server on this machine, under a name only RemoteHost.resolver knows.
# The system can't find the name, so a library that looks it up again doesn't get anywhere,
# and the resolver's second answer is a private address (DNS rebinding).
class PinnedHostTest < ActiveSupport::TestCase
  include WebPushTestHelper

  HOST = "rebound.invalid"
  # Nothing listens there
  DEAD = "127.0.0.2"

  setup do
    WebMock.disable!
    @resolver = RemoteHost.resolver
    @lookups = 0
    answer_with [ "127.0.0.1" ], [ "10.1.2.3" ]

    # The server is on this machine, which is never allowed outside these tests
    @local = RemoteHost::LOCAL
    silence_warnings { RemoteHost.const_set(:LOCAL, []) }

    @authority = Tempfile.new([ "authority", ".pem" ])
    @authority.write(TlsTestServer::AUTHORITY.to_pem)
    @authority.close
    @certificate_file = ENV["SSL_CERT_FILE"]
    ENV["SSL_CERT_FILE"] = @authority.path
    trust_authority
  end

  teardown do
    @server&.stop
    ENV["SSL_CERT_FILE"] = @certificate_file
    @authority.unlink
    silence_warnings { RemoteHost.const_set(:LOCAL, @local) }
    RemoteHost.resolver = @resolver
    WebMock.enable!
  end

  test "SMTP connects to the address that was checked and asks for the certificate of the name" do
    serve_smtp

    assert smtp_service.check_login(timeout: 5)
    assert_equal 1, @lookups
    assert_equal [ HOST ], @server.names
    assert_equal 1, @server.connections
  end

  test "SMTP goes on to the next address, and still checks the certificate against the name" do
    answer_with [ DEAD, "127.0.0.1" ]
    serve_smtp
    assert smtp_service.check_login(timeout: 5)

    @server.stop
    serve_smtp(certificate_for: "another.invalid")
    assert_raises(OpenSSL::SSL::SSLError) { smtp_service.check_login(timeout: 5) }
  end

  test "IMAP connects to the address that was checked and asks for the certificate of the name" do
    serve_imap

    assert imap_service.check_login(timeout: 5)
    assert_equal 1, @lookups
    assert_equal [ HOST ], @server.names
    assert_equal 1, @server.connections
  end

  test "IMAP goes on to the next address, and still checks the certificate against the name" do
    answer_with [ DEAD, "127.0.0.1" ]
    serve_imap
    assert imap_service.check_login(timeout: 5)

    @server.stop
    serve_imap(certificate_for: "another.invalid")
    assert_raises(OpenSSL::SSL::SSLError) { imap_service.check_login(timeout: 5) }
  end

  test "a calendar request connects to the address that was checked and keeps the name" do
    serve_http

    assert_equal 200, caldav_service.send(:propfind, url).status
    assert_equal 1, @lookups
    assert_equal [ HOST ], @server.names
    assert_equal "#{HOST}:#{@server.port}", @requests.sole[:host]
  end

  test "a redirect is checked again, and refused when the name points inside by then" do
    serve_http("HTTP/1.1 307 Temporary Redirect\r\nLocation: /dav/\r\nContent-Length: 0\r\n\r\n")

    error = assert_raises(CaldavSyncService::ConnectionError) { caldav_service.send(:propfind, url) }
    assert_match "private network", error.message
    assert_equal 1, @server.connections
  end

  test "a change to an event is sent once, to the next address when the first doesn't answer" do
    answer_with [ DEAD, "127.0.0.1" ]
    serve_http("HTTP/1.1 201 Created\r\nETag: \"new\"\r\nContent-Length: 0\r\n\r\n")
    event = calendars_events(:meeting)
    event.calendar.update!(remote_url: url)

    CaldavSyncService.new(event.calendar.account).create_event(event)

    assert_equal "new", event.reload.etag
    assert_equal 1, @lookups
    assert_equal "PUT", @requests.sole[:verb]
  end

  test "a change whose connection breaks isn't sent again to another address" do
    answer_with [ "127.0.0.1", DEAD ]
    serve_http("")

    assert_raises(CaldavSyncService::ConnectionError) { caldav_service.send(:put, url, "BEGIN:VCALENDAR") }
    assert_equal 1, @requests.size
  end

  test "a calendar server's certificate has to be the name's" do
    answer_with [ "127.0.0.1" ]
    serve_http(certificate_for: "another.invalid")

    assert_raises(OpenSSL::SSL::SSLError) { caldav_service.send(:propfind, url) }
    assert_raises(OpenSSL::SSL::SSLError) { caldav_service.send(:put, url, "BEGIN:VCALENDAR") }
    assert_empty @requests
  end

  test "a push goes to the addresses that were checked and keeps the name" do
    serve_http("HTTP/1.1 201 Created\r\nContent-Length: 0\r\n\r\n")

    assert_equal "201", push([ DEAD, "127.0.0.1" ]).code
    assert_equal [ HOST ], @server.names
    assert_equal "POST", @requests.sole[:verb]

    @server.stop
    serve_http(certificate_for: "another.invalid")
    assert_raises(OpenSSL::SSL::SSLError) { push([ "127.0.0.1" ]) }
  end

  private

  # Every lookup gets the next answer, the last one from then on
  def answer_with(*answers)
    RemoteHost.resolver = ->(host) do
      assert_equal HOST, host
      @lookups += 1
      answers.size > 1 ? answers.shift : answers.first
    end
  end

  # What Net::SMTP and Net::IMAP trust when they aren't given a store. The authority is
  # this process's own, and its key is gone with it.
  def trust_authority
    OpenSSL::SSL::SSLContext::DEFAULT_CERT_STORE.add_cert(TlsTestServer::AUTHORITY)
  rescue OpenSSL::X509::StoreError
    # It has it already
  end

  def smtp_service
    SmtpSendService.new(mails_accounts(:primary).tap { it.assign_attributes(smtp_host: HOST, smtp_port: @server.port, smtp_auth: "plain", smtp_tls: true) })
  end

  def imap_service
    ImapSyncService.new(mails_accounts(:primary).tap { it.assign_attributes(imap_host: HOST, imap_port: @server.port, imap_ssl: true) })
  end

  def caldav_service = CaldavSyncService.new(calendars_accounts(:icloud_account))

  def url = "https://#{HOST}:#{@server.port}/dav/"

  def push(addresses)
    subscription = sample_push_subscription_params(endpoint: url)
    with_vapid_keys do |keys|
      PushNotifications::Request.new(
        message: "Hello",
        subscription: { endpoint: url, keys: subscription.slice(:p256dh, :auth) },
        vapid: keys.merge(subject: "mailto:admin@example.com")
      ).deliver(URI.parse(url), addresses)
    end
  end

  def serve_smtp(certificate_for: HOST)
    @server = TlsTestServer.new(certificate_for) do |socket, server|
      socket.write "220 ready\r\n"
      while (line = socket.gets)
        case line
        when /\AEHLO/ then socket.write "250-#{HOST}\r\n250-STARTTLS\r\n250 AUTH PLAIN\r\n"
        when /\ASTARTTLS/
          socket.write "220 go ahead\r\n"
          socket = server.secure(socket)
        when /\AAUTH/ then socket.write "235 welcome\r\n"
        when /\AQUIT/
          socket.write "221 bye\r\n"
          break
        end
      end
    end
  end

  def serve_imap(certificate_for: HOST)
    @server = TlsTestServer.new(certificate_for) do |socket, server|
      socket = server.secure(socket)
      socket.write "* OK [CAPABILITY IMAP4rev1] ready\r\n"
      while (line = socket.gets)
        tag, command = line.split
        socket.write "* BYE\r\n" if command == "LOGOUT"
        socket.write "#{tag} OK done\r\n"
        break if command == "LOGOUT"
      end
    end
  end

  def serve_http(answer = "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n", certificate_for: HOST)
    requests = @requests = []
    @server = TlsTestServer.new(certificate_for) do |socket, server|
      socket = server.secure(socket)
      verb = socket.gets.split.first
      headers = {}
      while (line = socket.gets.chomp).present?
        name, value = line.split(": ", 2)
        headers[name.downcase] = value
      end
      socket.read(headers["content-length"].to_i)
      requests << { verb: verb, host: headers["host"] }
      socket.write answer
      socket.close
    end
  end
end
