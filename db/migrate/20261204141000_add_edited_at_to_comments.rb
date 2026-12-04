# frozen_string_literal: true

class AddEditedAtToComments < ActiveRecord::Migration[8.1]
  def change
    add_column :comments, :edited_at, :datetime
    add_column :todo_comments, :edited_at, :datetime
  end
end
