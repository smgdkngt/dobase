# frozen_string_literal: true

module Mcp
  module Tools
    module Docs
      extend Declaring

      def self.document
        { tool_id: tool_id("docs"), document_id: id("The document's id", required: true) }
      end

      def self.path(call)
        "/tools/#{call.arg(:tool_id)}/docs/documents/#{call.arg(:document_id)}"
      end

      def self.if_updated_at
        text("Only write if the document's updated_at still matches this ISO 8601 timestamp (returns 409 otherwise)")
      end

      tool "doc_list", "List documents", "A docs tool's documents, last edited first, 30 a page, with the start of each.",
        params: {
          tool_id: tool_id("docs"),
          query: text("Only documents whose title or text has these words"),
          page: number("Page number, from 1")
        }, read_only: true do
        get "/tools/#{arg(:tool_id)}/docs", q: arg(:query), page: arg(:page)
      end

      tool "doc_show", "Show a document", "A document's title and whole content, as plain text, Markdown and HTML.",
        params: document, read_only: true do
        get Docs.path(self)
      end

      tool "doc_create", "Write a document", "Adds a document to a docs tool.",
        params: { tool_id: tool_id("docs"), title: text("Its title (Untitled without one)"),
                  content: text("Its content, plain text (or HTML with html: true, or Markdown with markdown: true)"),
                  html: html_flag, markdown: markdown_flag } do
        attributes = { title: arg(:title) }.compact
        attributes.merge!(rich_params(:content, :content)) if given?(:content)
        post "/tools/#{arg(:tool_id)}/docs/documents", docs_document: attributes
      end

      tool "doc_update", "Change a document",
        "Changes a document's title or replaces its whole content (prefer doc_append or doc_edit for partial edits). " \
        "Refused while someone has the document open in the editor, or if if_updated_at no longer matches.",
        params: document.merge(
          title: text("A new title"),
          content: text("The whole new content, plain text (or HTML with html: true, or Markdown with markdown: true)"),
          html: html_flag,
          markdown: markdown_flag,
          if_updated_at: if_updated_at
        ) do
        attributes = { title: arg(:title) }.compact
        attributes.merge!(rich_params(:content, :content)) if given?(:content)
        raise Tool::Error, "Nothing to change" if attributes.empty?

        payload = { docs_document: attributes }
        payload[:if_updated_at] = arg(:if_updated_at) if given?(:if_updated_at)
        patch Docs.path(self), payload
      end

      tool "doc_append", "Append to a document",
        "Adds content to the end of a document without replacing the rest. Refused while someone has the document open in the editor.",
        params: document.merge(
          content: text("Text to append, plain text (or HTML with html: true, or Markdown with markdown: true)", required: true),
          html: html_flag,
          markdown: markdown_flag,
          if_updated_at: if_updated_at
        ) do
        payload = rich_params(:content, :content)
        payload[:if_updated_at] = arg(:if_updated_at) if given?(:if_updated_at)
        post "#{Docs.path(self)}/append", payload
      end

      tool "doc_edit", "Edit part of a document",
        "Replaces a plain-text passage that appears once inside a single text node (use markdown: true to format the replacement as inline Markdown). " \
        "Refused if the passage spans formatting boundaries, while someone has the document open in the editor, or if if_updated_at no longer matches.",
        params: document.merge(
          replace: text("Exact plain text to replace (must appear once within a single unformatted run)", required: true),
          with: text("Replacement text (may be empty to remove the match; inline Markdown when markdown: true)", required: true),
          markdown: flag("Format the replacement text (with) as inline Markdown instead of plain text"),
          if_updated_at: if_updated_at
        ) do
        content_format = arg(:markdown) ? "markdown" : "text"
        payload = { replace: @arguments["replace"].to_s, with: @arguments["with"].to_s, content_format: }
        payload[:if_updated_at] = arg(:if_updated_at) if given?(:if_updated_at)
        post "#{Docs.path(self)}/replacement", payload
      end

      tool "doc_trash", "List trashed documents", "Trashed documents in a docs tool, newest first (kept for 30 days).",
        params: { tool_id: tool_id("docs") }, read_only: true do
        get "/tools/#{arg(:tool_id)}/docs/trash"
      end

      tool "doc_delete", "Delete a document", "Moves a document to the trash (kept for 30 days).", params: document, destructive: true do
        delete Docs.path(self)
      end

      tool "doc_restore", "Restore a document", "Restores a trashed document.", params: document do
        post "#{Docs.path(self)}/restoration"
      end
    end
  end
end
