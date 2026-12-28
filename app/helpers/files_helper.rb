# frozen_string_literal: true

module FilesHelper
  # Rails' default list has no table or task-list tags, which markdown files do use.
  MARKDOWN_TAGS = (ActionView::Base.sanitized_allowed_tags.to_a +
    %w[table thead tbody tfoot tr td th input]).freeze
  MARKDOWN_ATTRIBUTES = (ActionView::Base.sanitized_allowed_attributes.to_a +
    %w[align colspan rowspan type checked disabled]).freeze

  # A table of a few kilobytes can name more cells than a page holds, and marking up some
  # texts takes longer the more there is of it: past these the file is shown as its text
  MAX_MARKDOWN_HTML = 1.megabyte
  MAX_HIGHLIGHT_SECONDS = 2

  # Markdown from a file someone sent, as HTML that is safe to put on the page: raw HTML in
  # the file is escaped rather than rendered, and the result goes through the sanitizer
  # too. Links open in a new tab, since a preview sits inside the app.
  def markdown_preview(text)
    html = Commonmarker.to_html(text.to_s, options: {
      render: { unsafe: false, hardbreaks: false },
      extension: { table: true, strikethrough: true, autolink: true, tasklist: true, footnotes: true }
    })

    return tag.pre(text) if html.bytesize > MAX_MARKDOWN_HTML

    safe = sanitize(html, tags: MARKDOWN_TAGS, attributes: MARKDOWN_ATTRIBUTES)
    externalize_links(pictures_as_links(safe), rel: "noopener noreferrer")
  rescue ArgumentError
    # Nested deeper than is read
    tag.pre(text)
  end

  # A picture in a markdown file is at an address outside the app, and loading it tells
  # whoever sent the file that it was opened, when and from where: what mail keeps
  # pictures from outside back for. So a preview loads none; a picture is a link to it.
  def pictures_as_links(html)
    fragment = Nokogiri::HTML5.fragment(html.to_s)
    fragment.css("img").each do |picture|
      address = picture["src"].to_s
      text = picture["alt"].presence || address
      if address.match?(%r{\Ahttps?://}i)
        link = fragment.document.create_element("a", href: address)
        link.content = text
        picture.replace(link)
      else
        picture.replace(fragment.document.create_text_node(text))
      end
    end
    fragment.to_html
  end

  # Where a file is shown in the app (Tools::FilePreviewsController): `file` is what a
  # record has attached, `attachment.file` or one of a message's `files`
  def file_preview_path(tool, file, **options)
    tool_file_preview_path(tool, file.respond_to?(:attachment) ? file.attachment : file, **options)
  end

  def file_preview_url(tool, file, **options)
    tool_file_preview_url(tool, file.respond_to?(:attachment) ? file.attachment : file, **options)
  end

  # Where it is downloaded, behind the same check (Tools::FileDownloadsController)
  def file_download_path(tool, file)
    tool_file_download_path(tool, file.respond_to?(:attachment) ? file.attachment : file)
  end

  def file_download_url(tool, file)
    tool_file_download_url(tool, file.respond_to?(:attachment) ? file.attachment : file)
  end

  # A link that opens a file in the viewer over the page (shared/file_viewer) instead of
  # going anywhere
  def link_to_file_preview(tool, file, **options, &block)
    options[:data] = (options[:data] || {}).merge(turbo_frame: "file_viewer")
    link_to(file_preview_path(tool, file), **options, &block)
  end

  # The lexer for a file's name, or nil when Rouge doesn't know the language —
  # plain text, a log, a csv. Rouge guesses from the text as well, which lands
  # on something for anything, so only the name is trusted here.
  def code_lexer(filename)
    lexer = ::Rouge::Lexer.guess_by_filename(filename.to_s)
    lexer unless lexer == ::Rouge::Lexers::PlainText
  rescue ::Rouge::Guesser::Ambiguous => e
    e.alternatives.first
  rescue StandardError
    nil
  end

  # A code file with its keywords, strings and comments marked up. Rouge escapes
  # the text it formats, so what comes back is safe to put on the page.
  def highlighted_code(text, lexer)
    formatter = ::Rouge::Formatters::HTML.new
    text = text.to_s.gsub("\r\n", "\n") # as the lexer reads it
    formatter.format(tokens_within_time(lexer.new.lex(text), text)).html_safe
  end

  # The marked up pieces of a text, and when that takes too long the rest of it in one piece
  def tokens_within_time(tokens, text)
    Enumerator.new do |pieces|
      ends = Process.clock_gettime(Process::CLOCK_MONOTONIC) + MAX_HIGHLIGHT_SECONDS
      read = 0
      tokens.each do |kind, piece|
        pieces.yield(kind, piece)
        read += piece.bytesize
        next if Process.clock_gettime(Process::CLOCK_MONOTONIC) < ends

        pieces.yield(::Rouge::Token::Tokens::Text, text.byteslice(read..).to_s.scrub)
        break
      end
    end
  end

  def file_sort_next_dir(field, current_sort, current_dir)
    if current_sort == field
      current_dir == "asc" ? "desc" : "asc"
    else
      ::Files::Item::DEFAULT_SORT_DIRECTIONS.fetch(field, "asc")
    end
  end

  def file_search_words(query)
    query.to_s.scan(/"([^"]+)"|(\S+)/).map { |phrase, word| (phrase || word).squish }.reject(&:empty?).uniq(&:downcase).first(8)
  end
end
