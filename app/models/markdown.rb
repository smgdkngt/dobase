# frozen_string_literal: true

class Markdown
  BLOCK_ELEMENTS = %w[
    p div h1 h2 h3 h4 h5 h6 section article header footer main aside nav address center
    figure figcaption details summary dl dt dd table thead tbody tfoot tr td th caption form fieldset
    blockquote ul ol pre hr
  ].freeze

  COMMONMARKER_OPTIONS = {
    render: { unsafe: false, escape: true, github_pre_lang: false, hardbreaks: false },
    extension: { header_ids: nil, strikethrough: true, autolink: true }
  }.freeze

  COMMONMARKER_PLUGINS = { syntax_highlighter: nil }.freeze
  INLINE_ELEMENTS = %w[strong em del code a br].freeze
  SAFE_LINK_SCHEMES = /\A(?:https?:|mailto:)/i

  def self.to_html(text)
    return "" if text.blank?

    Commonmarker.to_html(text.to_s, options: COMMONMARKER_OPTIONS, plugins: COMMONMARKER_PLUGINS).strip
  end

  # Converts inline Markdown to an HTML fragment (no wrapping <p>). Returns nil
  # when the input produces block elements (headings, lists, quotes, code fences,
  # multiple paragraphs) or non-inline elements such as images.
  def self.to_inline_html(text)
    raw = text.to_s
    return "" if raw.empty?
    return raw if raw.strip.empty?

    leading = raw[/\A[ \t]*/]
    trailing = raw[/[ \t]*\z/]
    fragment = Loofah.html5_fragment(to_html(raw.strip))

    nodes = if fragment.children.all?(&:text?)
      fragment.children
    elsif fragment.children.size == 1 && fragment.children.first.element? && fragment.children.first.name == "p"
      fragment.children.first.children
    else
      return nil
    end

    container = Nokogiri::HTML5::DocumentFragment.parse("")
    nodes.each { |child| container.add_child(child) }

    container.css("*").each do |element|
      return nil unless INLINE_ELEMENTS.include?(element.name)

      if element.name == "a"
        href = element["href"].to_s.strip
        if href.empty? || !href.match?(SAFE_LINK_SCHEMES)
          element.replace(element.children)
          next
        end
        element.attribute_nodes.each { |attr| attr.remove unless %w[href title].include?(attr.name) }
      else
        element.attribute_nodes.each(&:remove)
      end
    end

    "#{leading}#{container.to_html}#{trailing}"
  rescue ArgumentError
    nil
  end

  def self.from_html(html)
    return "" if html.blank?

    new(html).to_s
  rescue ArgumentError
    ""
  end

  def initialize(html)
    @fragment = Loofah.html5_fragment(html.to_s)
    @fragment.css("style, script, title, head").each(&:remove)
  end

  def to_s
    blocks(@fragment.children).join("\n\n")
  end

  private

  def blocks(nodes)
    result = []
    inline = +""

    nodes.each do |node|
      if node.element? && block?(node)
        flush_inline(result, inline)
        inline = +""
        result.concat(block(node))
      else
        inline << inline_text(node)
      end
    end

    flush_inline(result, inline)
    result
  end

  def flush_inline(result, inline)
    cleaned = clean_inline(inline)
    result << cleaned unless cleaned.empty?
  end

  def block?(node)
    BLOCK_ELEMENTS.include?(node.name)
  end

  def block(node)
    case node.name
    when /\Ah([1-6])\z/
      heading = clean_inline(node.children.map { |child| inline_text(child) }.join).tr("\n", " ").squeeze(" ")
      heading.empty? ? [] : [ "#{"#" * Regexp.last_match(1).to_i} #{heading}" ]
    when "blockquote"
      quoted = blocks(node.children).join("\n\n")
      return [] if quoted.empty?

      [ quoted.lines(chomp: true).map { |line| line.empty? ? ">" : "> #{line}" }.join("\n") ]
    when "ul", "ol"
      rendered = list(node)
      rendered.empty? ? [] : [ rendered ]
    when "pre"
      [ fenced_code(node) ]
    when "hr"
      [ "---" ]
    else
      blocks(node.children)
    end
  end

  def list(node)
    items = node.element_children.select { |child| child.name == "li" }
    start = node.name == "ol" ? (node["start"].presence&.to_i || 1) : 1

    items.each_with_index.filter_map do |item, index|
      marker = node.name == "ol" ? "#{start + index}. " : "- "
      content = list_item_content(item)
      next if content.empty?

      indent = " " * marker.length
      lines = content.lines(chomp: true)
      first = "#{marker}#{lines.first}"
      rest = lines.drop(1).map { |line| line.empty? ? "" : "#{indent}#{line}" }
      ([ first ] + rest).join("\n")
    end.join("\n")
  end

  def list_item_content(item)
    parts = []
    inline = +""

    item.children.each do |child|
      if child.element? && %w[ul ol].include?(child.name)
        flush_inline(parts, inline)
        inline = +""
        nested = list(child)
        parts << nested unless nested.empty?
      elsif child.element? && block?(child)
        flush_inline(parts, inline)
        inline = +""
        parts.concat(block(child))
      else
        inline << inline_text(child)
      end
    end

    flush_inline(parts, inline)
    return "" if parts.empty?

    parts.each_with_index.map do |part, index|
      if index.zero?
        part
      elsif part.start_with?("- ", /\d+\. /)
        "\n#{part}"
      else
        "\n\n#{part}"
      end
    end.join
  end

  def fenced_code(node)
    code_node = node.element_children.find { |child| child.name == "code" }
    language = code_language(node, code_node)
    text = (code_node || node).text.sub(/\r?\n\z/, "")
    longest = text.scan(/`+/).map(&:length).max || 0
    fence = "`" * [ 3, longest + 1 ].max
    "#{fence}#{language}\n#{text}\n#{fence}"
  end

  def code_language(pre_node, code_node)
    return pre_node["lang"].to_s.strip if pre_node["lang"].present?

    classes = code_node&.[]("class").to_s
    classes[/\blanguage-([a-zA-Z0-9_+-]+)/, 1].to_s
  end

  def inline_text(node)
    return node.text.gsub(/[ \t\r\n]+/, " ") if node.text?
    return "" unless node.element?

    case node.name
    when "br"
      "  \n"
    when "strong", "b"
      wrap_inline(children_inline(node), "**")
    when "em", "i"
      wrap_inline(children_inline(node), "*")
    when "del", "s", "strike"
      wrap_inline(children_inline(node), "~~")
    when "code"
      inline_code(node.text)
    when "a"
      inline_link(node)
    when "img"
      inline_image(node)
    when "action-text-attachment"
      inline_attachment(node)
    else
      children_inline(node)
    end
  end

  def children_inline(node)
    node.children.map do |child|
      child.element? && block?(child) ? "\n#{blocks(child.children).join("\n")}\n" : inline_text(child)
    end.join
  end

  def wrap_inline(text, marker)
    return "" if text.strip.empty?

    leading = text[/\A\s*/]
    trailing = text[/\s*\z/]
    inner = text.strip
    "#{leading}#{marker}#{inner}#{marker}#{trailing}"
  end

  def inline_code(text)
    return "" if text.empty?

    longest = text.scan(/`+/).map(&:length).max || 0
    ticks = "`" * (longest + 1)
    padded = text.start_with?("`") || text.end_with?("`") || (text.start_with?(" ") && text.end_with?(" ") && !text.strip.empty?)
    padded ? "#{ticks} #{text} #{ticks}" : "#{ticks}#{text}#{ticks}"
  end

  def inline_link(node)
    href = node["href"].to_s.strip
    text = clean_inline(children_inline(node))
    return text if href.empty?
    return href if text.empty? || text == href

    "[#{text}](#{href})"
  end

  def inline_image(node)
    src = node["src"].to_s.strip
    alt = node["alt"].to_s.strip
    return alt if src.empty?

    "![#{alt}](#{src})"
  end

  def inline_attachment(node)
    name = node["caption"].presence || node["filename"].presence
    return "[#{name}]" if name

    clean_inline(node.text)
  end

  def clean_inline(text)
    text.gsub(/ {2}\n/, "\0")
      .gsub(/ *\n */, "\n")
      .gsub(/\A[\s\0]+|[\s\0]+\z/, "")
      .gsub(/\0/, "  \n")
      .gsub(/ {2,}(?!\n)/, " ")
  end
end
