# frozen_string_literal: true

require "socket"
require "openssl"

# A server on this machine that speaks just enough of a protocol to be connected to for
# real, with a certificate from an authority of the tests' own.
class TlsTestServer
  AUTHORITY_KEY = OpenSSL::PKey::RSA.new(2048)

  def self.certificate(name, key, issuer: nil)
    OpenSSL::X509::Certificate.new.tap do |certificate|
      certificate.version = 2
      certificate.serial = rand(1..1_000_000_000)
      certificate.subject = OpenSSL::X509::Name.new([ [ "CN", name ] ])
      certificate.issuer = issuer&.subject || certificate.subject
      certificate.public_key = key
      certificate.not_before = 1.hour.ago.to_time
      certificate.not_after = 1.day.from_now.to_time

      extensions = OpenSSL::X509::ExtensionFactory.new(issuer || certificate, certificate)
      if issuer
        certificate.add_extension(extensions.create_extension("subjectAltName", "DNS:#{name}"))
      else
        certificate.add_extension(extensions.create_extension("basicConstraints", "CA:TRUE", true))
        certificate.add_extension(extensions.create_extension("keyUsage", "keyCertSign", true))
      end
      certificate.sign(AUTHORITY_KEY, "SHA256")
    end
  end

  AUTHORITY = certificate("Dobase test authority", AUTHORITY_KEY)

  attr_reader :port, :names, :connections, :errors

  # name: who the certificate is for. The block gets every connection, and the server for `secure`.
  def initialize(name, &conversation)
    @names, @connections, @errors = [], 0, []
    @context = OpenSSL::SSL::SSLContext.new
    @context.key = OpenSSL::PKey::RSA.new(2048)
    @context.cert = self.class.certificate(name, @context.key, issuer: AUTHORITY)
    @context.servername_cb = ->((_socket, asked)) { @names << asked; nil }

    @listener = TCPServer.new("127.0.0.1", 0)
    @port = @listener.addr[1]
    @thread = Thread.new { serve(conversation) }
  end

  # The connection once it's encrypted. `names` has the names asked for (SNI).
  def secure(socket)
    OpenSSL::SSL::SSLSocket.new(socket, @context).tap do |secured|
      secured.sync_close = true
      secured.accept
    end
  end

  def stop
    @thread.kill
    @thread.join
    @listener.close
  end

  private

  def serve(conversation)
    loop do
      socket = @listener.accept
      @connections += 1
      conversation.call(socket, self)
    rescue IOError, SystemCallError, OpenSSL::SSL::SSLError => error
      # A client that doesn't trust the certificate hangs up
      @errors << error
    ensure
      socket&.close
    end
  end
end
