# frozen_string_literal: true

module Docs
  class Document < ApplicationRecord
    include Trackable
    self.table_name = "documents"

    belongs_to :tool
    belongs_to :locked_by, class_name: "User", optional: true

    has_rich_text :content
    # The shared copy everyone edits at once, as Yjs changes; see Docs::Update
    has_many :updates, class_name: "Docs::Update", foreign_key: :document_id, dependent: :delete_all

    validates :title, presence: true

    # Most recently edited first, by the time the documents list shows (edited_at)
    scope :active, -> { where(trashed_at: nil) }
    scope :trashed, -> { where.not(trashed_at: nil) }
    scope :recently_trashed, -> { trashed.order(trashed_at: :desc, id: :desc) }
    scope :ordered, -> { order(Arel::Nodes::NamedFunction.new("COALESCE", [ arel_table[:last_edited_at], arel_table[:updated_at] ]).desc, id: :desc) }

    def trashed? = trashed_at.present?

    def trash!(at: Time.current)
      return if trashed?

      update!(trashed_at: at, locked_by: nil, locked_at: nil)
    end

    def restore!
      return unless trashed?

      update!(trashed_at: nil)
    end

    # How long someone counts as still having the document open after the last
    # word from their browser
    LOCK_TIMEOUT = 5.minutes

    # Someone has this document open in the editor. Several people can write in
    # it at once, so this isn't a lock between them — it tells everyone else,
    # the documents list and the API, that the text is moving under their feet.
    def locked?
      locked_by_id.present? && locked_at.present? && locked_at > LOCK_TIMEOUT.ago
    end

    # Throws away the shared copy, so the next page to open the document builds
    # a fresh one from the text as it is saved now. This is what makes a write
    # from outside the editor (the API) stick instead of being edited back out.
    #
    # A page that still has the old copy open would go on adding to it, and
    # changes to a copy that is gone fit nowhere. So each copy has a number:
    # DocumentSyncChannel takes no more changes for an older one, and the open
    # editors are told to start over from the saved text. They hear which copy
    # is the document's now, because the news can reach a page that only just
    # joined that one.
    def reset_shared_copy!
      transaction do
        updates.delete_all
        increment!(:shared_copy_generation)
      end

      current = self.class.where(id: id).pick(:shared_copy_generation)
      DocumentSyncChannel.broadcast_to(self, { type: "replaced", generation: current })
    end

    # Whether what was assigned differs from what is saved: the title, or the
    # text (an empty text for a document that never had one is no change)
    def edited?
      return true if title_changed?
      return false unless rich_text_content&.changed?

      !(rich_text_content.new_record? && rich_text_content.body.blank?)
    end

    # When the content was last changed. Taking the edit lock touches updated_at too.
    def edited_at
      last_edited_at || updated_at
    end

    def preview_text(length: 200)
      return "" if content.blank?

      content.to_plain_text.squish.truncate(length)
    end

    # HTML preview for grid cards — truncates to a safe length and turns <a>
    # into <span> to avoid invalid nested links inside link_to blocks. The links
    # are found by parsing, never by searching the string: an attribute may hold
    # text that looks like a tag. Parsing the cut-off text again closes any tags
    # broken by the truncation, and drops one cut off halfway.
    def preview_html
      return "" if content.body.blank?

      fragment = Nokogiri::HTML5.fragment(content.body.to_s)
      fragment.css("a").each do |link|
        link.name = "span"
        link.attribute_nodes.each(&:remove)
      end
      Nokogiri::HTML5.fragment(fragment.to_html[0, 1500]).to_html.html_safe
    end

    def broadcast_content_update
      DocumentChannel.broadcast_to(self, {
        type: "content_updated",
        title: title,
        content_html: content.to_s,
        edited_by: updated_by&.name,
        edited_at: "just now"
      })
    end
  end
end
