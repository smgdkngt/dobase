# frozen_string_literal: true

module Files
  class Share < ApplicationRecord
    self.table_name = "file_shares"

    has_secure_password validations: false

    belongs_to :shareable, polymorphic: true
    belongs_to :created_by, class_name: "User", optional: true
    validates :created_by, presence: true, on: :create

    validates :token, presence: true, uniqueness: true
    validate :expires_at_must_be_valid

    before_validation :generate_token, on: :create

    scope :active, -> { where("expires_at IS NULL OR expires_at > ?", Time.current) }
    scope :expired, -> { where("expires_at <= ?", Time.current) }

    def self.frame_id(shareable)
      kind = shareable.is_a?(Files::Folder) ? "folder" : "file"
      "share-content-#{kind}-#{shareable.id}"
    end

    # The share form asks for a day, not a moment. A link set to expire on a day
    # should still work that day, so a plain date means the end of it.
    def expires_at=(value)
      @invalid_expires_at = false

      if value.blank?
        super(nil)
      elsif value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        super(Date.iso8601(value).in_time_zone.end_of_day)
      elsif value.is_a?(String)
        parsed = Time.zone.parse(value)
        parsed ? super(parsed) : (@invalid_expires_at = true)
      elsif value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone) || value.is_a?(Date)
        super(value)
      else
        @invalid_expires_at = true
      end
    rescue ArgumentError, Date::Error
      @invalid_expires_at = true
    end

    def reload(...)
      @invalid_expires_at = false
      super
    end

    def expired?
      expires_at.present? && expires_at <= Time.current
    end

    def active?
      !expired?
    end

    def password_protected?
      password_digest.present?
    end

    def update_settings(expires_at: nil, password: nil, remove_password: false, expires_at_present: true)
      self.expires_at = expires_at.presence if expires_at_present
      if ActiveModel::Type::Boolean.new.cast(remove_password)
        self.password_digest = nil
      elsif password.present?
        self.password = password
      end
      save
    end

    def increment_download!
      increment!(:download_count)
    end

    def tool
      case shareable
      when Files::Item then shareable.tool
      when Files::Folder then shareable.tool
      end
    end

    def folder?
      shareable_type == "Files::Folder"
    end

    def file?
      shareable_type == "Files::Item"
    end

    private

    def expires_at_must_be_valid
      errors.add(:expires_at, :invalid) if @invalid_expires_at
    end

    def generate_token
      self.token = SecureRandom.urlsafe_base64(32)
    end
  end
end
