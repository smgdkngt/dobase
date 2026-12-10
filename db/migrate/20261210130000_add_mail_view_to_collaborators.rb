# frozen_string_literal: true

class AddMailViewToCollaborators < ActiveRecord::Migration[8.1]
  def change
    add_column :collaborators, :mail_view, :string
  end
end
