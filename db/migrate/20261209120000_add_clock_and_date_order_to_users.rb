# frozen_string_literal: true

class AddClockAndDateOrderToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :clock, :string
    add_column :users, :date_order, :string
  end
end
