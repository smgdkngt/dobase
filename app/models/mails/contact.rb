# frozen_string_literal: true

module Mails
  class Contact < ApplicationRecord
    self.table_name = "mail_contacts"

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"

    validates :email_address, presence: true, uniqueness: { scope: :mail_account_id }

    normalizes :name, with: ->(name) { name.strip.presence }

    scope :search, ->(query) {
      where("name LIKE :q OR email_address LIKE :q", q: "%#{query}%")
    }

    scope :most_contacted, -> { order(times_contacted: :desc) }
    scope :alphabetical, -> { order(Arel.sql("LOWER(COALESCE(NULLIF(name, ''), email_address)) ASC"), :email_address) }
  end
end
