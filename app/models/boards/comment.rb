# frozen_string_literal: true

module Boards
  class Comment < ApplicationRecord
    self.table_name = "comments"

    include Mentionable
    include PostedVia

    belongs_to :card, class_name: "Boards::Card"
    # Kept when the author deletes their account (the column is nullified)
    belongs_to :user, optional: true
    validates :user, presence: true, on: :create

    has_rich_text :body

    before_validation :strip_trailing_empty_paragraphs
    validates :body, presence: true

    before_update :capture_body_change
    after_create_commit :notify_collaborators
    after_create_commit { card.record_event(:commented, comment_id: id, excerpt: Event.excerpt(body.to_plain_text)) }
    after_update_commit :handle_body_update

    def body_changed?
      association(:rich_text_body).target&.body_changed? || false
    end

    private

    def strip_trailing_empty_paragraphs
      return unless body&.body.present?

      html = body.body.to_html
      cleaned = html.gsub(%r{(<p>(?:<br\s*/?>|\s)*</p>\s*)+\z}, "")
      body.body = cleaned if cleaned != html
    end

    def capture_body_change
      rich_text = association(:rich_text_body).target
      @body_changed_on_update = rich_text&.body_changed? || false
      if @body_changed_on_update
        @previous_mentioned_user_ids = mentioned_user_ids_in(rich_text.body_in_database&.to_html)
        self.edited_at = Time.current unless edited_at_changed?
      else
        @previous_mentioned_user_ids = nil
      end
    end

    def handle_body_update
      return unless @body_changed_on_update

      previous_ids = @previous_mentioned_user_ids || []
      @body_changed_on_update = false
      @previous_mentioned_user_ids = nil

      notify_new_mentions(previous_ids)
      card.record_event(:comment_edited, comment_id: id, excerpt: Event.excerpt(body.to_plain_text))
    end

    def notify_new_mentions(previous_ids)
      new_ids = mentioned_user_ids - previous_ids
      return if new_ids.empty?

      tool = card.column.board.tool
      mentioned = mentioned_users_in(tool, excluding: author_to_skip, only_ids: new_ids).to_a
      return if mentioned.empty?

      MentionNotifier.with(
        mentioner: user, byline: (byline if agent?), tool: tool, context: "a comment on #{card.title}",
        comment: self, card: card,
        url: Rails.application.routes.url_helpers.tool_board_path(tool, card: card.id)
      ).deliver(mentioned)

      mentioned.each(&:prune_notifications!)
    end

    def notify_collaborators
      tool = card.column.board.tool
      audience = notification_audience(tool)
      return if audience.none?

      mentioned = mentioned_users_in(tool, excluding: author_to_skip).to_a
      mentioned_ids = mentioned.map(&:id)

      generic = audience.where.not(id: mentioned_ids)
      CardCommentNotifier.with(comment: self, commenter: user, card: card, tool: tool).deliver(generic) if generic.exists?

      if mentioned.any?
        MentionNotifier.with(
          mentioner: user, byline: (byline if agent?), tool: tool, context: "a comment on #{card.title}",
          comment: self, card: card,
          url: Rails.application.routes.url_helpers.tool_board_path(tool, card: card.id)
        ).deliver(mentioned)
      end

      audience.each(&:prune_notifications!)
    end
  end
end
