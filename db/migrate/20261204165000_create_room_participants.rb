# frozen_string_literal: true

class CreateRoomParticipants < ActiveRecord::Migration[8.1]
  def change
    create_table :room_participants do |t|
      t.references :room, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :nonce, null: false
      t.datetime :last_seen_at, null: false

      t.timestamps
    end

    add_index :room_participants, [ :room_id, :user_id, :nonce ], unique: true
    add_index :room_participants, :last_seen_at
  end
end
