# frozen_string_literal: true

require "ipaddr"
require "net/http"
require "net/imap"
require "net/smtp"
require "socket"

# Mail and calendar accounts connect to servers that users type in. Refuse the ones that
# resolve to this machine or to a private network, so an account can't be used to reach
# services that aren't meant to be public, like other containers or cloud metadata.
# Self-hosters with a mail or calendar server on their own network can allow private
# addresses with ALLOW_PRIVATE_NETWORK_HOSTS=true. Local addresses are never allowed.
#
# A name can resolve to something else the next time it's asked (DNS rebinding), so what
# was checked is also what is connected to: addresses! gives the checked addresses, and
# RemoteHost::Imap, RemoteHost::Smtp and start_http connect to those. They keep the name
# for TLS (SNI and the certificate) and for the Host header.
module RemoteHost
  class Forbidden < StandardError; end
  # The name server didn't answer this time. Asking again later may work.
  class LookupFailed < Forbidden; end

  LOCAL = %w[
    0.0.0.0/8 127.0.0.0/8 169.254.0.0/16 224.0.0.0/4 240.0.0.0/4
    ::/128 ::1/128 fe80::/10 ff00::/8
  ].map { |range| IPAddr.new(range) }.freeze

  PRIVATE = %w[10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 fc00::/7].map { |range| IPAddr.new(range) }.freeze

  # Returns the addresses a host name resolves to. Tests swap this for a fake.
  mattr_accessor :resolver, default: ->(host) { Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map(&:ip_address) }

  def self.verify!(host)
    addresses!(host)
    host
  end

  # The addresses to connect to for a host. In development nothing is checked and it's
  # the name itself, looked up as the connection is made.
  def self.addresses!(host)
    # Belt and braces: the demo switches off whatever talks to these servers
    raise Forbidden, "Mail and calendar servers can't be reached from the demo" if Demo.enabled?
    return [ host ] if Rails.env.development?

    verify_addresses!(host)
  end

  # Yields an address and the seconds it gets until the block has a connection, and returns
  # what the block returns. The block only connects: anything it sent could be sent twice.
  # IPv4 goes first, so a machine whose IPv6 leads nowhere doesn't wait for it every time.
  # Each address gets half of the time that is left and the last one all of it.
  def self.first_to_connect(addresses, timeout:)
    deadline = now + timeout
    addresses = addresses.partition { |address| address.to_s.exclude?(":") }.flatten
    failure = nil

    addresses.each do |address|
      left = [ deadline - now, 1 ].max
      return yield(address, address == addresses.last ? left : left / 2.0)
    rescue SystemCallError, SocketError, Net::OpenTimeout => error
      failure ||= error
    end

    raise failure
  end

  def self.now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # Net::HTTP#start with a block, to one of the checked addresses
  def self.start_http(http, addresses)
    first_to_connect(addresses, timeout: http.open_timeout) do |address, seconds|
      http.ipaddr = address
      http.open_timeout = seconds
      http.start
    end
    yield http
  ensure
    http.finish if http.started?
  end

  # Net::IMAP and Net::SMTP open their connection in tcp_socket, and use the name they
  # were made with for everything after it
  module CheckedAddresses
    def initialize(host, *arguments, addresses:, **options)
      @checked_addresses = addresses
      super(host, *arguments, **options)
    end

    private

    def tcp_socket(_host, port)
      RemoteHost.first_to_connect(@checked_addresses, timeout: open_timeout) do |address, seconds|
        socket = Socket.tcp(address, port, connect_timeout: seconds)
        # As Net::IMAP does itself: a connection that waits for mail is quiet for minutes
        socket.setsockopt(:SOCKET, :KEEPALIVE, true)
        socket
      rescue Errno::ETIMEDOUT
        raise Net::OpenTimeout, "Connecting to #{address}:#{port} timed out"
      end
    end
  end

  class Imap < Net::IMAP
    include CheckedAddresses
  end

  class Smtp < Net::SMTP
    include CheckedAddresses
  end

  def self.verify_addresses!(host, allow_private: private_networks_allowed?)
    raise Forbidden, "Mail and calendar servers can't be reached from the demo" if Demo.enabled?

    addresses = addresses_for(host)
    addresses.each do |address|
      ip = IPAddr.new(address.split("%").first).native

      if LOCAL.any? { |range| range.include?(ip) }
        raise Forbidden, "#{host} points to #{address}, a local address, which isn't allowed"
      elsif PRIVATE.any? { |range| range.include?(ip) } && !allow_private
        raise Forbidden, "#{host} points to #{address}, an address on a private network. " \
                         "To allow servers on your own network, set ALLOW_PRIVATE_NETWORK_HOSTS=true"
      end
    end

    addresses
  end

  def self.addresses_for(host)
    raise Forbidden, "No server name given" if host.blank?

    address = host.delete_prefix("[").delete_suffix("]")
    return [ address ] if ip_address?(address)

    addresses = Array(resolver.call(host)).uniq
    raise Forbidden, "#{host} could not be found" if addresses.empty?
    addresses
  rescue SocketError => error
    raise LookupFailed, "#{host} could not be looked up: #{error.message}" if temporary?(error)
    raise Forbidden, "#{host} could not be found"
  end

  def self.ip_address?(address)
    IPAddr.new(address)
    true
  rescue IPAddr::InvalidAddressError
    false
  end

  def self.temporary?(error)
    error.respond_to?(:error_code) && error.error_code == Socket::EAI_AGAIN
  end

  def self.private_networks_allowed?
    ENV["ALLOW_PRIVATE_NETWORK_HOSTS"] == "true"
  end
end
