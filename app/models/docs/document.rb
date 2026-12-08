# frozen_string_literal: true

module Docs
  class Document < ApplicationRecord
    class ReplacementError < StandardError; end

    include Trackable
    self.table_name = "documents"

    PREVIEW_LENGTH = 200
    SEARCH_MAX_LENGTH = 200
    SEARCH_MAX_WORDS = 8

    belongs_to :tool
    belongs_to :locked_by, class_name: "User", optional: true

    has_rich_text :content
    # The shared copy everyone edits at once, as Yjs changes; see Docs::Update
    has_many :updates, class_name: "Docs::Update", foreign_key: :document_id, dependent: :delete_all

    validates :title, presence: true

    before_save :refresh_search_title, if: :refresh_search_title?
    before_save :refresh_preview, if: :refresh_preview?

    # Most recently edited first, by the time the documents list shows (edited_at)
    scope :active, -> { where(trashed_at: nil) }
    scope :trashed, -> { where.not(trashed_at: nil) }
    scope :recently_trashed, -> { trashed.order(trashed_at: :desc, id: :desc) }
    scope :ordered, -> { order(Arel::Nodes::NamedFunction.new("COALESCE", [ arel_table[:last_edited_at], arel_table[:updated_at] ]).desc, id: :desc) }
    scope :search, ->(query) {
      words = search_words(query)
      next all if words.empty?

      binds = {}
      conditions = words.each_with_index.map do |typed, index|
        downcased = typed.downcase
        binds[:"w#{index}"] = "%#{sanitize_sql_like(downcased)}%"
        like = "LIKE :w#{index} ESCAPE '\\'"

        # Fallback for rows not yet backfilled by Docs::BackfillPreviewsJob.
        fallback_likes = [ like ]
        if typed != downcased
          binds[:"r#{index}"] = "%#{sanitize_sql_like(typed)}%"
          fallback_likes << "LIKE :r#{index} ESCAPE '\\'"
        end
        unfilled_title = fallback_likes.map { |clause| "documents.title #{clause}" }.join(" OR ")
        unfilled_body = fallback_likes.map { |clause| "rt.body #{clause}" }.join(" OR ")

        "(" \
          "documents.search_title #{like} OR " \
          "(documents.search_title IS NULL AND (#{unfilled_title})) OR " \
          "documents.search_text #{like} OR " \
          "(documents.search_text IS NULL AND EXISTS (" \
            "SELECT 1 FROM action_text_rich_texts rt " \
            "WHERE rt.record_type = 'Docs::Document' AND rt.record_id = documents.id " \
            "AND rt.name = 'content' AND (#{unfilled_body})" \
          "))" \
        ")"
      end

      where(conditions.join(" AND "), binds)
    }

    def self.search_words(query)
      query.to_s.squish.first(SEARCH_MAX_LENGTH)
        .scan(/"([^"]+)"|(\S+)/)
        .map { |phrase, word| (phrase || word).squish }
        .reject { |word| word.empty? || word == '"' }
        .uniq(&:downcase)
        .first(SEARCH_MAX_WORDS)
    end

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

    def edited_by_someone_else?(user)
      (updated_by_id || created_by_id) != user.id
    end

    def preview_text(length: PREVIEW_LENGTH)
      if !content_changed? && !self[:preview].nil? && length <= PREVIEW_LENGTH
        return self[:preview].truncate(length)
      end

      build_preview_text(length: length)
    end

    # HTML preview for grid cards — truncates to a safe length and turns <a>
    # into <span> to avoid invalid nested links inside link_to blocks. The links
    # are found by parsing, never by searching the string: an attribute may hold
    # text that looks like a tag. Parsing the cut-off text again closes any tags
    # broken by the truncation, and drops one cut off halfway.
    def preview_html
      if !content_changed? && !self[:preview_html].nil?
        return self[:preview_html].html_safe
      end

      build_preview_html
    end

    def refresh_search_title
      self[:search_title] = title.to_s.squish.downcase
    end

    def refresh_preview
      if association(:rich_text_content).loaded? && rich_text_content&.body.present?
        squished = rich_text_content.to_plain_text.squish
        self[:preview] = squished.truncate(PREVIEW_LENGTH)
        self[:preview_html] = build_preview_html.to_s
        self[:search_text] = squished.downcase
        self.word_count = squished.split.size
      else
        self[:preview] = ""
        self[:preview_html] = ""
        self[:search_text] = ""
        self.word_count = 0
      end
    end

    def stale_since?(timestamp)
      updated_at.utc.iso8601(3) != timestamp.utc.iso8601(3)
    end

    def append_html(html)
      existing = content.body&.to_html.to_s
      return html.to_s if existing.blank? || (content.to_plain_text.blank? && content.body.attachments.blank?)

      "#{existing}\n#{html}"
    end

    NON_EDITABLE_ELEMENTS = %w[script style title head noscript template action-text-attachment].freeze

    def sanitized_content_html(disable_checkboxes: false)
      return "" unless content.body

      Docs::Scrubber.sanitize(content.body.to_html, disable_checkboxes:)
    end

    def rendered_content_html
      return "" if content.body.blank?

      ApplicationController.render(partial: "tools/docs/documents/content", locals: { document: self })
    end

    def replace_content(replace:, with:, format: "text")
      format = format.to_s
      raise ArgumentError, "Unknown format: #{format}" unless %w[text markdown].include?(format)

      old_text = replace.to_s
      raise ReplacementError, "Text to replace can't be blank" if old_text.empty?

      replace_in_text_nodes(old_text, with.to_s, format:)
    end

    def broadcast_content_update
      DocumentChannel.broadcast_to(self, {
        type: "content_updated",
        title: title,
        content_html: rendered_content_html,
        edited_by: updated_by&.name,
        edited_at: "just now"
      })
    end

    def export_filename(extension)
      base = title.to_s.gsub(%r{[/\\:*?"<>|\x00-\x1f]}, " ").squish.gsub(/\A\.+|\.+\z/, "").first(120).strip
      base = "document" if base.empty?
      "#{base}.#{extension}"
    end

    def to_markdown
      body = Markdown.from_html(sanitized_content_html)
      heading = title.to_s.squish
      return "#{body}\n" if heading.empty?
      return "# #{heading}\n" if body.empty?
      return "#{body}\n" if body.lines.first.to_s.strip.casecmp?("# #{heading}")

      "# #{heading}\n\n#{body}\n"
    end

    def to_standalone_html(lang: I18n.locale.to_s, dir: Translation.direction, &attachment_url)
      escaped_title = ERB::Util.html_escape(title.to_s)
      body_html = standalone_body_html(&attachment_url)
      heading_html = standalone_starts_with_title?(body_html) ? "" : "<h1>#{escaped_title}</h1>\n"

      <<~HTML
        <!DOCTYPE html>
        <html lang="#{ERB::Util.html_escape(lang)}" dir="#{ERB::Util.html_escape(dir)}">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>#{escaped_title}</title>
        <style>
        :root { color-scheme: light dark; }
        body { margin: 0; padding: 2rem 1.25rem; font-family: system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; font-size: 1.0625rem; line-height: 1.65; color: CanvasText; background: Canvas; }
        article { max-width: 44rem; margin: 0 auto; }
        h1, h2, h3, h4 { line-height: 1.25; margin-block: 1.5rem 0.5rem; font-weight: 600; }
        article > :first-child { margin-block-start: 0; }
        h1 { font-size: 2rem; }
        h2 { font-size: 1.5rem; }
        h3 { font-size: 1.25rem; }
        p, ul, ol, blockquote, pre, table { margin-block: 0.75rem; }
        ul, ol { padding-inline-start: 1.5rem; }
        ul[data-type="taskList"] { list-style: none; padding-inline-start: 0; }
        ul[data-type="taskList"] ul[data-type="taskList"] { padding-inline-start: 1.5rem; margin-block: 0.25rem 0; }
        li[data-type="taskItem"] { display: flex; align-items: flex-start; gap: 0.5rem; margin-block: 0.25rem; }
        li[data-type="taskItem"] > label { display: inline-flex; align-items: center; flex-shrink: 0; margin-block-start: 0.35em; }
        li[data-type="taskItem"] > label > input[type="checkbox"] { width: 1rem; height: 1rem; margin: 0; opacity: 1; }
        li[data-type="taskItem"] > div { flex: 1; min-width: 0; }
        li[data-type="taskItem"] > div > p { margin-block: 0; }
        li[data-type="taskItem"][data-checked="true"] > div > p { text-decoration: line-through; color: GrayText; }
        table { display: block; max-width: 100%; overflow-x: auto; border-collapse: collapse; }
        th, td { border: 1px solid color-mix(in srgb, CanvasText 22%, transparent); padding-block: 0.45rem; padding-inline: 0.65rem; text-align: start; vertical-align: top; }
        th { background: color-mix(in srgb, CanvasText 6%, Canvas); font-weight: 600; }
        th > p, td > p { margin-block: 0; }
        blockquote { margin-inline: 0; padding-inline-start: 1rem; border-inline-start: 2px solid color-mix(in srgb, CanvasText 25%, transparent); color: GrayText; font-style: italic; }
        pre { padding: 0.75rem 1rem; border-radius: 0.5rem; background: color-mix(in srgb, CanvasText 7%, Canvas); overflow-x: auto; font-size: 0.875rem; line-height: 1.5; }
        code { padding: 0.125rem 0.35rem; border-radius: 0.25rem; background: color-mix(in srgb, CanvasText 7%, Canvas); font-size: 0.875em; }
        pre code { padding: 0; background: transparent; font-size: inherit; }
        a { color: LinkText; }
        img { max-width: 100%; height: auto; }
        @media print { body { padding: 0; } table { display: table; width: 100%; overflow: visible; } tr { break-inside: avoid; } thead { display: table-header-group; } }
        </style>
        </head>
        <body>
        <article>
        #{heading_html}#{body_html}
        </article>
        </body>
        </html>
      HTML
    end

    private

    def standalone_body_html(&attachment_url)
      html = sanitized_content_html(disable_checkboxes: true)
      return "" if html.empty?

      fragment = Nokogiri::HTML5.fragment(html)
      attachments_by_blob_id = standalone_embed_attachments
      fragment.css("action-text-attachment").each do |node|
        attachment = find_embed_attachment(node, attachments_by_blob_id)
        label = node["filename"].presence || attachment&.blob&.filename&.to_s.presence || node["caption"].presence || node.text.squish.presence
        href = standalone_attachment_href(attachment, &attachment_url)

        if href.present?
          link = fragment.document.create_element("a", href: href)
          link.content = label.presence || "attachment"
          replace_standalone_attachment(fragment, node, link)
        elsif label
          replace_standalone_attachment(fragment, node, fragment.document.create_text_node("[#{label}]"))
        else
          node.remove
        end
      end
      fragment.to_html
    end

    def standalone_embed_attachments
      return {} unless rich_text_content&.persisted?

      rich_text_content.embeds.attachments.includes(:blob).index_by(&:blob_id)
    end

    def find_embed_attachment(node, attachments_by_blob_id)
      return if attachments_by_blob_id.empty?

      sgid = node["sgid"].presence
      return unless sgid

      parsed = SignedGlobalID.parse(sgid, for: "attachable")
      return unless parsed&.model_name == "ActiveStorage::Blob"

      attachments_by_blob_id[parsed.model_id.to_i]
    end

    def standalone_attachment_href(attachment, &attachment_url)
      return unless attachment

      if attachment_url
        attachment_url.call(attachment)
      elsif tool_id
        Rails.application.routes.url_helpers.tool_file_download_path(tool_id, attachment)
      end
    end

    def replace_standalone_attachment(fragment, node, replacement)
      if node.parent == fragment
        paragraph = fragment.document.create_element("p")
        paragraph.add_child(replacement)
        node.replace(paragraph)
      else
        node.replace(replacement)
      end
    end

    def standalone_starts_with_title?(body_html)
      heading = title.to_s.squish
      return true if heading.empty?
      return false if body_html.empty?

      first = Nokogiri::HTML5.fragment(body_html).element_children.first
      first&.name == "h1" && first.text.squish.casecmp?(heading)
    end

    def refresh_search_title?
      new_record? || title_changed? || self[:search_title].nil?
    end

    def refresh_preview?
      new_record? || content_changed?
    end

    def content_changed?
      association(:rich_text_content).loaded? && rich_text_content&.changed?
    end

    def build_preview_text(length: PREVIEW_LENGTH)
      return "" if content.blank?

      content.to_plain_text.squish.truncate(length)
    end

    def build_preview_html
      return "" if content.body.blank?

      sanitized = sanitized_content_html(disable_checkboxes: true)
      fragment = Nokogiri::HTML5.fragment(sanitized)
      fragment.css("action-text-attachment").remove
      fragment.css("a").each do |link|
        link.name = "span"
        link.attribute_nodes.each(&:remove)
      end
      Nokogiri::HTML5.fragment(fragment.to_html[0, 1500]).to_html.html_safe
    end

    private

    def replace_in_text_nodes(old_text, new_text, format:)
      existing_html = content.body&.to_html.to_s
      plain_text = content.to_plain_text
      plain_count = plain_text.scan(old_text).size

      if plain_count > 1
        raise ReplacementError, "Text to replace appears #{plain_count} times; include more surrounding text so it matches once"
      end

      fragment = Loofah.html5_fragment(existing_html)
      matches = []
      fragment.traverse do |node|
        next unless editable_text_node?(node)

        hits = node.content.scan(old_text).size
        matches << [ node, hits ] if hits.positive?
      end

      node_count = matches.sum(&:last)
      if plain_count.zero?
        if format == "markdown"
          markdown_count = Markdown.from_html(sanitized_content_html).scan(old_text).size
          raise ReplacementError, "Text to replace appears #{markdown_count} times; include more surrounding text so it matches once" if markdown_count > 1
          raise ReplacementError, "Text to replace spans formatting boundaries and can't be replaced in place; match plain text within a single formatted run or update the document instead" if markdown_count == 1
        end
        raise ReplacementError, "Text to replace was not found in the document"
      end

      if node_count.zero?
        raise ReplacementError, "Text to replace spans formatting boundaries and can't be replaced in place; match a shorter unformatted passage or update the document instead"
      end
      if node_count > 1
        raise ReplacementError, "Text to replace appears #{node_count} times; include more surrounding text so it matches once"
      end

      target_node = matches.first.first
      index = target_node.content.index(old_text)
      before = target_node.content[0, index]
      after = target_node.content[(index + old_text.length)..]

      if format == "markdown"
        replace_text_node_with_markdown(fragment, target_node, before, new_text, after)
      else
        replace_text_node_with_plain_text(fragment, target_node, before, new_text, after)
      end

      fragment.to_html
    rescue ArgumentError
      raise ReplacementError, "Document structure is too deeply nested to edit in place"
    end

    def editable_text_node?(node)
      return false unless node.text?

      node.ancestors.none? do |ancestor|
        NON_EDITABLE_ELEMENTS.include?(ancestor.name) || (ancestor.name == "span" && ancestor["data-id"].present?)
      end
    end

    def replace_text_node_with_plain_text(fragment, target_node, before, new_text, after)
      if new_text.include?("\n")
        lines = new_text.split("\n", -1)
        nodes = [ fragment.document.create_text_node("#{before}#{lines.first}") ]
        lines.drop(1).each do |line|
          nodes << fragment.document.create_element("br")
          nodes << fragment.document.create_text_node(line)
        end
        nodes.last.content = "#{nodes.last.content}#{after}"
        nodes.each { |node| target_node.add_previous_sibling(node) }
        target_node.remove
      else
        target_node.content = "#{before}#{new_text}#{after}"
      end
    end

    def replace_text_node_with_markdown(fragment, target_node, before, new_text, after)
      if new_text.empty? || target_node.ancestors.any? { |ancestor| %w[code pre].include?(ancestor.name) }
        replace_text_node_with_plain_text(fragment, target_node, before, new_text, after)
        return
      end

      inline_html = Markdown.to_inline_html(new_text)
      if inline_html.nil?
        raise ReplacementError, "Replacement text in markdown mode only supports inline formatting; use append or update for block elements"
      end

      inline_fragment = Nokogiri::HTML5::DocumentFragment.new(fragment.document, inline_html)
      if target_node.ancestors.any? { |ancestor| ancestor.name == "a" } && inline_fragment.css("a").any?
        raise ReplacementError, "Replacement text can't nest a link inside an existing link"
      end

      target_node.add_previous_sibling(fragment.document.create_text_node(before)) unless before.empty?
      inline_fragment.children.to_a.each { |child| target_node.add_previous_sibling(child) }
      target_node.add_previous_sibling(fragment.document.create_text_node(after)) unless after.empty?
      target_node.remove
    end
  end
end
