# frozen_string_literal: true

module Calendars
  class Account < ApplicationRecord
    include EncryptedPassword

    self.table_name = "calendar_accounts"

    belongs_to :tool
    has_many :calendars, class_name: "Calendars::Calendar", foreign_key: "calendar_account_id", dependent: :destroy
    has_many :events, through: :calendars

    accepts_nested_attributes_for :calendars

    normalizes :caldav_url, with: ->(url) { url.strip }
    # Only when set, so an account saved before this check can still record how its syncs went
    with_options unless: :local?, if: -> { new_record? || will_save_change_to_caldav_url? } do
      validates :caldav_url, presence: true
      validate :caldav_url_is_a_web_address
    end
    validates :username, presence: true, unless: :local?
    validates :encrypted_password, presence: true, unless: :local?
    validate :password_typed_for_new_server, on: :update

    after_update :forget_addresses, if: -> { saved_change_to_caldav_url? || saved_change_to_username? }

    PROVIDERS = %w[fastmail icloud nextcloud google custom local].freeze
    AUTHENTICATION_FAILED = "The calendar server didn't accept the username or password"
    CONNECTION_SETTINGS = %w[caldav_url username encrypted_password].freeze
    # Where the password is sent: changing one of these asks for it again (EncryptedPassword)
    PASSWORD_GOES_TO = %w[caldav_url username].freeze

    def local?
      provider == "local"
    end

    # The last sync was turned down for the username or password (EncryptedPassword#waiting_after_refused_login?)
    def authentication_failed?
      sync_error? && sync_error == AUTHENTICATION_FAILED
    end

    private

    # The server says where its calendars and events are, and the password goes there. What
    # another server said, or this one of another user, is let go of: the next sync asks
    # again. The events stay, with the version (etag) that says the server had them.
    def forget_addresses
      Event.where(calendar_id: calendars.select(:id)).update_all(remote_href: nil)
      calendars.update_all(remote_url: nil, ctag: nil, sync_token: nil)
    end

    def caldav_url_is_a_web_address
      return if caldav_url.blank?

      uri = URI.parse(caldav_url)
      errors.add(:caldav_url, _("must be an http:// or https:// address")) unless uri.is_a?(URI::HTTP) && uri.host.present?
    rescue URI::InvalidURIError
      errors.add(:caldav_url, _("must be an http:// or https:// address"))
    end

    def encryption_salt
      "calendar account password"
    end
  end
end
