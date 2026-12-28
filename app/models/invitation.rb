# frozen_string_literal: true

class Invitation < ApplicationRecord
  STATUSES = %w[pending accepted declined].freeze

  belongs_to :tool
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
  scope :expired, -> { pending.where("expires_at <= ?", Time.current) }
  scope :active, -> { pending.not_expired }
  scope :declined, -> { where(status: "declined") }

  # Answering one is still possible for who got on the tool another way
  validate :cannot_invite_existing_member, if: :pending?
  validate :one_pending_invitation_per_address

  after_destroy :cleanup_invitee_notifications

  def self.parse_emails(input)
    Mails::Recipient.parse(input).flat_map do |recipient|
      words = recipient.address.split(/\s+/)
      if recipient.name.blank? && words.size > 1 && words.all? { |word| word.match?(URI::MailTo::EMAIL_REGEXP) }
        words
      else
        [ recipient.address ]
      end
    end.map { |address| address.strip.downcase }.reject(&:blank?).uniq
  end

  def self.accept_all!(invitations, user)
    accepted = []
    transaction do
      Array(invitations).each do |invitation|
        next unless invitation.acceptable? && invitation.for?(user)

        invitation.accept!(user, notify: false, cleanup: false)
        accepted << invitation
      end
    end

    if accepted.any?
      cleanup_notifications_for(user)
      notify_answers(accepted, answer: "accepted", respondent: user)
    end
    accepted
  end

  def self.decline_all!(invitations, respondent: nil)
    declined = []
    transaction do
      Array(invitations).each do |invitation|
        next unless invitation.acceptable?

        invitation.decline!(respondent: respondent, notify: false, cleanup: false)
        declined << invitation
      end
    end

    if declined.any?
      invited_user = respondent || User.find_by(email_address: declined.first.email)
      cleanup_notifications_for(invited_user) if invited_user
      notify_answers(declined, answer: "declined", respondent: respondent)
    end
    declined
  end

  def self.notify_answers(invitations, answer:, respondent: nil)
    Array(invitations).group_by(&:invited_by).each do |inviter, group|
      next unless inviter && inviter != respondent

      InvitationAnsweredNotifier.with(
        tool: group.first.tool,
        answer: answer,
        email: group.first.email,
        respondent: respondent,
        count: group.size
      ).deliver(inviter)
      inviter.prune_notifications!
    end
  end

  def self.cleanup_notifications_for(user)
    return unless user

    notifications = user.notifications.joins(:event)
      .where(noticed_events: { type: "ToolInvitationNotifier" })
      .includes(:event).to_a
    return if notifications.empty?

    active_tool_ids = active.where(email: user.email_address).pluck(:tool_id).to_set
    stale = notifications.select do |notification|
      params = notification.event.params || {}
      tool_ids = Array(params[:tool_ids]).map(&:to_i)
      if tool_ids.any?
        (tool_ids & active_tool_ids.to_a).empty?
      else
        inv = params[:invitation]
        inv.nil? || !inv.acceptable?
      end
    end
    return if stale.empty?

    event_ids = stale.map(&:event_id).uniq
    Noticed::Notification.where(id: stale.map(&:id)).delete_all
    orphaned_event_ids = Noticed::Event.where(id: event_ids).left_joins(:notifications).where(noticed_notifications: { id: nil }).pluck(:id)
    Noticed::Event.where(id: orphaned_event_ids).delete_all if orphaned_event_ids.any?
    ActionCable.server.broadcast("notifications:#{user.id}", { type: "unread_count", count: user.notifications.unread.count })
  end

  def expired?
    expires_at <= Time.current
  end

  def pending?
    status == "pending"
  end

  def acceptable?
    pending? && !expired? && tool&.active?
  end

  # An invitation is for its email address: only the account with that address may use it.
  def for?(user)
    user.email_address == email
  end

  def accept!(user, notify: true, cleanup: true)
    transaction do
      update!(status: "accepted", accepted_at: Time.current)
      tool.collaborators.create_with(role: "collaborator").find_or_create_by!(user: user)
    end
    self.class.cleanup_notifications_for(user) if cleanup
    self.class.notify_answers([ self ], answer: "accepted", respondent: user) if notify
  end

  def decline!(respondent: nil, notify: true, cleanup: true)
    update!(status: "declined")
    if cleanup
      invited_user = respondent || User.find_by(email_address: email)
      self.class.cleanup_notifications_for(invited_user) if invited_user
    end
    self.class.notify_answers([ self ], answer: "declined", respondent: respondent) if notify
  end

  def declined?
    status == "declined"
  end

  private

  def cleanup_invitee_notifications
    invited_user = User.find_by(email_address: email)
    self.class.cleanup_notifications_for(invited_user) if invited_user
  end

  def generate_token
    self.token ||= SecureRandom.urlsafe_base64(32)
  end

  def set_expiry
    self.expires_at ||= 7.days.from_now
  end

  # The database enforces one pending invitation per address per tool; say so
  # rather than letting the constraint raise.
  def one_pending_invitation_per_address
    return unless tool && pending?

    others = tool.invitations.pending.where(email: email)
    others = others.where.not(id: id) if persisted?
    errors.add(:email, _("has already been invited")) if others.exists?
  end

  def cannot_invite_existing_member
    return unless tool
    if tool.collaborators.joins(:user).exists?(users: { email_address: email })
      errors.add(:email, _("is already a member of this tool"))
    end
  end
end
