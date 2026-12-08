# frozen_string_literal: true

module Files
  class FolderVisit < ApplicationRecord
    self.table_name = "files_folder_visits"

    belongs_to :user
    belongs_to :folder, class_name: "Files::Folder"

    def self.record(user, folder, at: Time.current)
      upsert({ user_id: user.id, folder_id: folder.id, visited_at: at }, unique_by: %i[user_id folder_id])
    end

    def self.with_new_files(user, folders)
      folders = folders.to_a
      return Set.new if folders.empty?

      ids = folders.map(&:id)
      latest = Files::Item.active.where(folder_id: ids)
        .where("file_items.created_by_id IS NULL OR file_items.created_by_id != ?", user.id)
        .group(:folder_id).maximum(:created_at)
      return Set.new if latest.empty?

      visited_at = where(user:, folder_id: latest.keys).pluck(:folder_id, :visited_at).to_h
      counted_from = Collaborator.news_counted_from(user, folders.map(&:tool_id).uniq)

      folders.select do |folder|
        since = visited_at[folder.id] || counted_from[folder.tool_id]
        latest[folder.id] && since && latest[folder.id] > since
      end.to_set(&:id)
    end
  end
end
