# frozen_string_literal: true

require "time"
require "uri"

module PushNotifications
  class Error < StandardError; end

  DEFAULT_TTL = 86_400
  OPEN_TIMEOUT = 5
  READ_TIMEOUT = 10
  MAX_RETRY_AFTER = 3600

  ALLOWED_ENDPOINT_HOSTS = [
    /\Afcm\.googleapis\.com\z/,
    /\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+push\.services\.mozilla\.com\z/,
    /\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+push\.apple\.com\z/,
    /\A(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+notify\.windows\.com\z/
  ].freeze

  # web-push makes the request, but would look the host up again to send it. This sends it
  # to the addresses that were checked, and reads the answer as web-push does.
  class Request < ::WebPush::Request
    def deliver(uri, addresses)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = OPEN_TIMEOUT
      http.read_timeout = READ_TIMEOUT

      response = RemoteHost.start_http(http, addresses) { |connection| connection.post(uri.request_uri, body, headers) }
      verify_response(response)
      response
    end
  end

  @rate_limit_lock = Mutex.new
  @rate_limited_until = {}

  module_function

  def config
    Rails.application.config.x.web_push
  end

  def public_key
    config&.public_key
  end

  def private_key
    config&.private_key
  end

  def subject
    config&.subject
  end

  def valid_subject?(value = subject)
    str = value.to_s.strip
    return false unless str.start_with?("mailto:", "https:")

    uri = URI.parse(str)
    (uri.is_a?(URI::MailTo) && uri.to.present?) || (uri.is_a?(URI::HTTPS) && uri.host.present?)
  rescue URI::Error
    false
  end

  def configured?
    return false if Demo.enabled?

    public_key.present? && private_key.present? && valid_subject?
  end

  def warn_if_misconfigured(logger: Rails.logger)
    if subject.present? && !valid_subject?
      logger&.warn("WebPush disabled: VAPID_SUBJECT must start with mailto: or https:")
    elsif (public_key.present? || private_key.present?) && subject.blank?
      logger&.warn("WebPush disabled: VAPID_SUBJECT is missing and must start with mailto: or https:")
    end
  end

  def deliverable_to?(recipient)
    return false unless configured?
    return false unless recipient.respond_to?(:push_subscriptions)
    return false if NotificationPresence.online?(recipient.id)

    recipient.push_subscriptions.exists?
  end

  def payload_send(endpoint:, p256dh:, auth:, message:, ttl: DEFAULT_TTL, urgency: "normal")
    raise Error, "Web Push is not configured" unless configured?

    uri, addresses = checked_endpoint(endpoint)

    vapid = {
      subject: subject,
      public_key: public_key,
      private_key: private_key
    }
    vapid[:pem] = private_key if private_key.to_s.include?("-----BEGIN")

    Request.new(
      message: message.to_s,
      subscription: { endpoint: endpoint.to_s, keys: { p256dh: p256dh.to_s, auth: auth.to_s } },
      vapid: vapid,
      ttl: ttl.to_i,
      urgency: urgency.to_s
    ).deliver(uri, addresses)
  end

  def allowed_endpoint_host?(host)
    normalized = host.to_s.downcase
    ALLOWED_ENDPOINT_HOSTS.any? { |pattern| pattern.match?(normalized) }
  end

  def verify_endpoint!(endpoint)
    checked_endpoint(endpoint).first
  end

  # The endpoint's URI, and the addresses its host was checked to have
  def checked_endpoint(endpoint)
    uri = URI.parse(endpoint.to_s)
    unless uri.is_a?(URI::HTTPS) && uri.host.present? && uri.port == 443 && uri.userinfo.nil? && allowed_endpoint_host?(uri.host)
      raise Error, "Invalid push endpoint"
    end

    [ uri, RemoteHost.verify_addresses!(uri.host, allow_private: false) ]
  rescue URI::Error, RemoteHost::Forbidden => error
    raise Error, error.message
  end

  def parse_retry_after(value)
    raw = value.to_s.strip
    return nil if raw.empty?

    if /\A\d+\z/.match?(raw)
      raw.to_i
    else
      seconds = (Time.httpdate(raw) - Time.current).ceil
      seconds.positive? ? seconds : 0
    end
  rescue ArgumentError
    nil
  end

  def record_rate_limit(subscription_id, retry_after)
    seconds = retry_after.to_i.clamp(0, MAX_RETRY_AFTER)
    return if seconds <= 0

    until_time = Time.current + seconds
    @rate_limit_lock.synchronize do
      @rate_limited_until.delete_if { |_id, expiry| expiry <= Time.current }
      @rate_limited_until[subscription_id] = until_time
    end
    Rails.cache.write(rate_limit_cache_key(subscription_id), until_time.to_f, expires_in: seconds.seconds)
  end

  def rate_limited?(subscription_id)
    now = Time.current
    local = @rate_limit_lock.synchronize do
      expiry = @rate_limited_until[subscription_id]
      if expiry && expiry <= now
        @rate_limited_until.delete(subscription_id)
        nil
      else
        expiry
      end
    end
    return true if local

    cached = Rails.cache.read(rate_limit_cache_key(subscription_id))
    cached.present? && cached.to_f > now.to_f
  end

  def reset_rate_limits!
    ids = @rate_limit_lock.synchronize do
      keys = @rate_limited_until.keys
      @rate_limited_until.clear
      keys
    end
    ids.each { |id| Rails.cache.delete(rate_limit_cache_key(id)) }
  end

  def rate_limit_cache_key(subscription_id)
    "web_push:rate_limited:#{subscription_id}"
  end
end
