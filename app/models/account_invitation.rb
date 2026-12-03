# frozen_string_literal: true

class AccountInvitation < ApplicationRecord
  STATUSES = %w[pending accepted declined].freeze

  belongs_to :invited_by, class_name: "User"

  validates :email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :token, presence: true, uniqueness: true
  validates :status, presence: true, inclusion: { in: STATUSES }
  validates :expires_at, presence: true

  normalizes :email, with: ->(e) { e.strip.downcase }

  before_validation :generate_token, on: :create
  before_validation :set_expiry, on: :create

  scope :pending, -> { where(status: "pending") }
  scope :not_expired, -> { where("expires_at > ?", Time.current) }
  scope :active, -> { pending.not_expired }
  scope :declined, -> { where(status: "declined") }

  validate :cannot_invite_existing_user
  validate :one_pending_invitation_per_address

  def expired?
    expires_at < Time.current
  end

  def pending?
    status == "pending"
  end

  def acceptable?
    pending? && !expired?
  end

  def for?(user)
    user.email_address == email
  end

  def accept!
    update!(status: "accepted", accepted_at: Time.current)
  end

  def decline!
    update!(status: "declined")
  end

  def declined?
    status == "declined"
  end

  private

  def generate_token
    self.token ||= SecureRandom.urlsafe_base64(32)
  end

  def set_expiry
    self.expires_at ||= 7.days.from_now
  end

  def cannot_invite_existing_user
    return unless pending? && email.present?

    if User.exists?(email_address: email)
      errors.add(:email, _("already has an account"))
    end
  end

  def one_pending_invitation_per_address
    return unless pending? && email.present?

    others = self.class.pending.where(email: email)
    others = others.where.not(id: id) if persisted?
    errors.add(:email, _("has already been invited")) if others.exists?
  end
end
