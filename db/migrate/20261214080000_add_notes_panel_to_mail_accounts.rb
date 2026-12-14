# frozen_string_literal: true

class AddNotesPanelToMailAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :mail_accounts, :notes_panel, :boolean, default: true, null: false
  end
end
