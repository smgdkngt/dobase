# frozen_string_literal: true

class CreateCardActivities < ActiveRecord::Migration[8.1]
  def change
    create_table :card_activities do |t|
      t.references :card, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :kind, null: false
      t.string :detail
      t.datetime :created_at, null: false
    end

    add_index :card_activities, [ :card_id, :created_at ]
  end
end
