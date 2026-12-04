# frozen_string_literal: true

class AddDueDateIndexes < ActiveRecord::Migration[8.1]
  def change
    add_index :cards, :due_date
    add_index :todo_items, :due_date
  end
end
