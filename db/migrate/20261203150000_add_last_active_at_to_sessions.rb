# frozen_string_literal: true

class AddLastActiveAtToSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :sessions, :last_active_at, :datetime
    add_index :sessions, :last_active_at

    reversible do |direction|
      direction.up { execute "UPDATE sessions SET last_active_at = CURRENT_TIMESTAMP" }
    end
  end
end
