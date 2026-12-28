# frozen_string_literal: true

module EncryptedPassword
  extend ActiveSupport::Concern

  SYNC_STATUSES = %w[pending syncing synced error].freeze
  # How long the scheduled sync leaves an account alone after its server turned the login down
  LOGIN_RETRY = 1.hour
  # How long syncs go wrong before the tool's page says so above what it shows
  HICCUP = 1.hour
  # How long an account goes without a sync before its tool's owners hear of it
  STALL_NOTICE = 24.hours
  # How long after that they hear it once more, when it still hasn't synced
  STALL_REMINDER = 1.week

  included do
    validates :sync_status, inclusion: { in: SYNC_STATUSES }

    before_update :password_stays_with_its_server

    scope :synced, -> { where(sync_status: "synced") }
    scope :needs_sync, -> { where(sync_status: %w[pending error]) }
  end

  def password
    return nil if encrypted_password.blank?
    encryptor.decrypt_and_verify(encrypted_password)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage
    begin
      plain = legacy_encryptor.decrypt_and_verify(encrypted_password)
      update_column(:encrypted_password, encryptor.encrypt_and_sign(plain))
      plain
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      nil
    end
  end

  def password=(new_password)
    return if new_password.blank?
    self.encrypted_password = encryptor.encrypt_and_sign(new_password)
  end

  def synced?
    sync_status == "synced"
  end

  def syncing?
    sync_status == "syncing"
  end

  def sync_error?
    sync_status == "error"
  end

  # The last sync went wrong, and not as a hiccup that is over by the next one: by then none had
  # gone well for an hour, or the login was turned down. As of that last sync and not of now, so
  # it only changes when a sync ends, which is when open pages hear of it (SyncCalendarsJob).
  def sync_stopped?
    sync_error? && (authentication_failed? || last_synced_at.nil? || last_synced_at <= updated_at - HICCUP)
  end

  # Since when what is here isn't up to date, and why. A mail sync can break off halfway too (Mails::Account).
  def behind_since = last_synced_at
  def behind_because = sync_error

  def mark_syncing!
    update!(sync_status: "syncing", sync_error: nil)
  end

  def mark_synced!
    update!(sync_status: "synced", last_synced_at: Time.current, sync_error: nil)
  end

  # When it went wrong, also when it went wrong the same way as before (waiting_after_refused_login?)
  def mark_sync_error!(message)
    update!(sync_status: "error", sync_error: message, updated_at: Time.current)
  end

  # Trying the same credentials every few minutes could get an account locked, so after a
  # login that was turned down the scheduled sync waits. Not for good: a server can turn a
  # good login down for a moment (iCloud does), and then nobody would hear of new mail
  # until someone asked for a sync by hand.
  def waiting_after_refused_login?
    authentication_failed? && updated_at > LOGIN_RETRY.ago
  end

  # A failing sync shows on the tool's page, which nobody may open for days. After a day
  # without one the tool's owners are told, and once more a week later when nothing changed (SyncStalledNotifier).
  # An account that never synced shows its error where it was set up.
  def tell_owners_of_stall
    return unless behind_since&.before?(STALL_NOTICE.ago)

    since = behind_since.iso8601
    told = tool.notification_events.where(type: "SyncStalledNotifier").select { |event| event.params[:since] == since }
    return if told.many? || told.any? { |event| event.created_at.after?(STALL_REMINDER.ago) }

    SyncStalledNotifier.with(account: self, tool: tool, since: since, error: behind_because)
      .deliver(User.where(id: tool.collaborators.owners.select(:user_id)))
  end

  private

  # The password that is kept goes only where it was typed for. A tool can have several
  # owners: one of them could otherwise have another's password sent to a server of their own.
  def password_typed_for_new_server
    # Not on top of what is wrong with those settings themselves
    return if errors.any? || encrypted_password_was.blank? || will_save_change_to_encrypted_password?
    return unless changed.intersect?(self.class::PASSWORD_GOES_TO)

    errors.add(:password, _("has to be entered again when the server or the username changes"))
  end

  # Someone else can have saved between reading the account and saving it, and only what
  # changed is written: a password typed for the one server would end up beside the other.
  # Asked within the save's own transaction, which holds the database's one write lock.
  def password_stays_with_its_server
    where_it_goes = self.class::PASSWORD_GOES_TO
    return unless changed.intersect?([ *where_it_goes, "encrypted_password" ])
    kept = self.class.uncached { self.class.where(id: id).pick(*where_it_goes) }
    return if kept == where_it_goes.map { |setting| attribute_in_database(setting) }

    errors.add(:password, _("has to be entered again when the server or the username changes"))
    throw :abort
  end

  def encryptor
    key = ActiveSupport::KeyGenerator.new(
      Rails.application.secret_key_base
    ).generate_key(encryption_salt, 32)
    ActiveSupport::MessageEncryptor.new(key)
  end

  def legacy_encryptor
    key = Rails.application.secret_key_base[0, 32]
    ActiveSupport::MessageEncryptor.new(key)
  end

  # Override in including class to provide a unique salt
  def encryption_salt
    raise NotImplementedError, "#{self.class} must define #encryption_salt"
  end
end
