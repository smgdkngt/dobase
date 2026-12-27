# frozen_string_literal: true

# Stands in for the SMTP server, so no test sends real email.
module SmtpTestHelper
  class FakeSmtp
    attr_reader :deliveries, :logins
    attr_accessor :open_timeout, :read_timeout

    # refuses_login: the error the server answers a login with, like Net::SMTPAuthenticationError
    def initialize(refuses_login: nil)
      @deliveries = []
      @logins = []
      @refuses_login = refuses_login
    end

    def start(_host, username = nil, password = nil, _auth = nil)
      @logins << [ username, password ]
      raise @refuses_login if @refuses_login
      yield self
    end

    def send_message(message, from, recipients)
      @deliveries << { message: message, from: from, recipients: recipients }
    end
  end

  # A mail server on a real socket, for what Net::SMTP does itself: encrypting before it logs in.
  # It keeps every line it was sent and whether that came in encrypted. encryption is :starttls,
  # :from_the_start (port 465) or nil for a server that offers none.
  class SmtpServer
    HOST = "smtp.example.com"
    Line = Data.define(:text, :encrypted)

    attr_reader :lines, :messages

    def initialize(encryption: nil)
      @encryption = encryption
      @lines = []
      @messages = []
      make_certificate
      @server = TCPServer.new("127.0.0.1", 0)
      @thread = Thread.new { loop { serve(@server.accept) } }
      @thread.report_on_exception = false
    end

    def close
      @thread.kill
      @server.close
    end

    def commands = lines.map { |line| line.text.split.first }

    # smtp as the app made it, except that its connection comes here and it trusts this server's certificate
    def reached_by(smtp)
      port = @server.addr[1]
      smtp.define_singleton_method(:tcp_socket) { |*| TCPSocket.open("127.0.0.1", port) }
      smtp.read_timeout = 5
      store = OpenSSL::X509::Store.new.tap { |trusted| trusted.add_cert(@certificate) }
      %i[@ssl_context_tls @ssl_context_starttls].each { |name| smtp.instance_variable_get(name)&.cert_store = store }
      smtp
    end

    private

    def serve(socket)
      encrypted = @encryption == :from_the_start
      socket = encrypt(socket) if encrypted
      socket.write("220 #{HOST} ESMTP\r\n")

      while (text = socket.gets&.chomp)
        @lines << Line.new(text: text, encrypted: encrypted)
        case text
        when /\AEHLO/
          offer = "250-STARTTLS\r\n" if @encryption == :starttls && !encrypted
          socket.write("250-#{HOST}\r\n#{offer}250 AUTH PLAIN\r\n")
        when "STARTTLS"
          socket.write("220 Go ahead\r\n")
          socket = encrypt(socket)
          encrypted = true
        when /\AAUTH/ then socket.write("235 Welcome\r\n")
        when "DATA"
          socket.write("354 Go ahead\r\n")
          @messages << socket.gets("\r\n.\r\n")
          socket.write("250 Taken\r\n")
        when "QUIT" then socket.write("221 Bye\r\n")
        else socket.write("250 OK\r\n")
        end
      end
    rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
      # The client hung up
    ensure
      socket.close
    end

    def encrypt(socket)
      context = OpenSSL::SSL::SSLContext.new
      context.cert = @certificate
      context.key = @key
      OpenSSL::SSL::SSLSocket.new(socket, context).tap { |encrypted| encrypted.sync_close = true; encrypted.accept }
    end

    def make_certificate
      @key = OpenSSL::PKey::EC.generate("prime256v1")
      @certificate = OpenSSL::X509::Certificate.new
      @certificate.version = 2
      @certificate.serial = 1
      @certificate.subject = @certificate.issuer = OpenSSL::X509::Name.new([ [ "CN", HOST ] ])
      @certificate.public_key = @key
      @certificate.not_before = Time.now - 1.day
      @certificate.not_after = Time.now + 1.day
      extensions = OpenSSL::X509::ExtensionFactory.new(@certificate, @certificate)
      @certificate.add_extension(extensions.create_extension("basicConstraints", "CA:TRUE", true))
      @certificate.add_extension(extensions.create_extension("subjectAltName", "DNS:#{HOST}"))
      @certificate.sign(@key, "SHA256")
    end
  end

  # Every SmtpSendService in the block connects, the way it does to any mail server, to an SmtpServer
  def with_smtp_server(encryption: nil)
    server = SmtpServer.new(encryption: encryption)
    SmtpSendService.singleton_class.define_method(:new) do |*args|
      super(*args).tap { |service| service.define_singleton_method(:build_smtp) { server.reached_by(super()) } }
    end
    yield server
  ensure
    SmtpSendService.singleton_class.remove_method(:new)
    server&.close
  end

  # Email that SmtpSendService sends in the block, the app server's included, goes
  # to a FakeSmtp. Returns what the mail server would have been given.
  def capture_smtp_deliveries
    smtp = FakeSmtp.new
    SmtpSendService.singleton_class.define_method(:new) do |*args|
      super(*args).tap { |service| service.define_singleton_method(:build_smtp) { smtp } }
    end
    yield
    smtp.deliveries
  ensure
    SmtpSendService.singleton_class.remove_method(:new)
  end

  # Every SmtpSendService in the block talks to smtp
  def with_smtp(smtp)
    SmtpSendService.singleton_class.define_method(:new) do |*args|
      super(*args).tap { |service| service.define_singleton_method(:build_smtp) { smtp } }
    end
    yield
  ensure
    SmtpSendService.singleton_class.remove_method(:new)
  end
end

ActiveSupport.on_load(:active_support_test_case) do
  include SmtpTestHelper
end
