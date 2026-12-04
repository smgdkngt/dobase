# frozen_string_literal: true

class PushSubscription < ApplicationRecord
  belongs_to :user
  belongs_to :session, optional: true

  scope :newest_first, -> { order(Arel.sql("COALESCE(last_used_at, created_at) DESC"), id: :desc) }

  validates :endpoint, presence: true, uniqueness: true, length: { maximum: 2048 }
  validates :p256dh, presence: true, length: { maximum: 255 }
  validates :auth, presence: true, length: { maximum: 255 }
  validate :valid_endpoint_url
  validate :valid_encryption_keys
  validate :session_belongs_to_user

  def self.subscribe!(user:, endpoint:, p256dh:, auth:, user_agent: nil, session: nil, replace: false)
    existing = find_by(endpoint: endpoint.to_s)
    subscription = if existing && (existing.user_id == user.id || replace)
      existing
    else
      new(endpoint: endpoint.to_s)
    end

    subscription.assign_attributes(
      user: user,
      session: session,
      p256dh: p256dh.to_s,
      auth: auth.to_s,
      user_agent: user_agent.to_s.first(500).presence,
      last_used_at: Time.current
    )
    subscription.save!
    subscription
  end

  private

  def valid_endpoint_url
    return if endpoint.blank?

    PushNotifications.verify_endpoint!(endpoint)
  rescue PushNotifications::Error
    errors.add(:endpoint, :invalid)
  end

  def valid_encryption_keys
    if p256dh.present? && !valid_p256dh?(p256dh)
      errors.add(:p256dh, :invalid)
    end
    if auth.present? && !valid_auth?(auth)
      errors.add(:auth, :invalid)
    end
  end

  def valid_p256dh?(value)
    bytes = WebPush.decode64(value)
    return false unless bytes.bytesize == 65 && bytes.getbyte(0) == 0x04

    group = OpenSSL::PKey::EC::Group.new("prime256v1")
    OpenSSL::PKey::EC::Point.new(group, OpenSSL::BN.new(bytes, 2)).on_curve?
  rescue ArgumentError, OpenSSL::PKey::EC::Point::Error, OpenSSL::PKey::ECError, OpenSSL::BNError
    false
  end

  def valid_auth?(value)
    WebPush.decode64(value).bytesize == 16
  rescue ArgumentError
    false
  end

  def session_belongs_to_user
    return if session.blank? || session.user_id == user_id

    errors.add(:session, :invalid)
  end
end
