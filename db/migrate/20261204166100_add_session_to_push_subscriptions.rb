# frozen_string_literal: true

class AddSessionToPushSubscriptions < ActiveRecord::Migration[8.1]
  def change
    add_reference :push_subscriptions, :session, null: true, foreign_key: { on_delete: :cascade }
  end
end
