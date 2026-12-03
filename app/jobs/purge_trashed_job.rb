# frozen_string_literal: true

class PurgeTrashedJob < ApplicationJob
  queue_as :default

  RETENTION = 30.days

  def perform
    cutoff = RETENTION.ago
    changed_tools = Set.new

    old_documents = Docs::Document.trashed.where(trashed_at: ...cutoff)
    changed_tools.merge(old_documents.distinct.pluck(:tool_id))
    old_documents.find_each(&:destroy)

    old_folders = Files::Folder.trashed.where(trashed_at: ...cutoff).order(depth: :asc, id: :asc)
    changed_tools.merge(old_folders.reorder(nil).distinct.pluck(:tool_id))
    old_folders.each do |folder|
      folder.destroy if Files::Folder.exists?(folder.id)
    end

    old_items = Files::Item.trashed.where(trashed_at: ...cutoff)
    changed_tools.merge(old_items.distinct.pluck(:tool_id))
    old_items.find_each(&:destroy)

    Tool.deleted.where(deleted_at: ...cutoff).find_each(&:destroy)

    Tool.active.where(id: changed_tools).find_each(&:announce_change)
  end
end
