# frozen_string_literal: true

class AddWorkspaceHintDismissedAtToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :workspace_hint_dismissed_at, :datetime
  end
end
