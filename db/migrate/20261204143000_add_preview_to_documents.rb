# frozen_string_literal: true

class AddPreviewToDocuments < ActiveRecord::Migration[8.1]
  def change
    add_column :documents, :preview, :text
    add_column :documents, :preview_html, :text
    add_column :documents, :search_title, :string
    add_column :documents, :search_text, :text
  end
end
