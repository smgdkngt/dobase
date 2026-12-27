# frozen_string_literal: true

class Markdown
  BLOCK_ELEMENTS = %w[
    p div h1 h2 h3 h4 h5 h6 section article header footer main aside nav address center
    figure figcaption details summary dl dt dd table thead tbody tfoot tr td th caption form fieldset
    blockquote ul ol pre hr
  ].freeze

  COMMONMARKER_OPTIONS = {
    render: { unsafe: false, escape: true, github_pre_lang: false, hardbreaks: false },
    extension: { header_ids: nil, strikethrough: true, autolink: true, table: false, tasklist: false }
  }.freeze

  DOCUMENT_COMMONMARKER_OPTIONS = {
    render: COMMONMARKER_OPTIONS[:render],
    extension: COMMONMARKER_OPTIONS[:extension].merge(table: true, tasklist: true)
  }.freeze

  COMMONMARKER_PLUGINS = { syntax_highlighter: nil }.freeze
  INLINE_ELEMENTS = %w[strong em del code a br].freeze
  SAFE_LINK_SCHEMES = /\A(?:https?:|mailto:)/i

  def self.to_html(text, document: false, table_class: nil)
    return "" if text.blank?

    options = document ? DOCUMENT_COMMONMARKER_OPTIONS : COMMONMARKER_OPTIONS
    options = options.merge(extension: options[:extension].merge(table: true)) if table_class
    html = Commonmarker.to_html(text.to_s, options: options, plugins: COMMONMARKER_PLUGINS).strip
    html = classify_tables(html, table_class) if table_class
    document ? normalize_task_lists(html) : html
  end

  def self.classify_tables(html, table_class)
    return html unless html.include?("<table")

    fragment = Loofah.html5_fragment(html)
    fragment.css("table").each { |table| table["class"] = table_class }
    fragment.to_html.strip
  end

  def self.normalize_task_lists(html)
    return html unless html.include?('type="checkbox"')

    fragment = Loofah.html5_fragment(html)
    fragment.css("ul, ol").reverse_each do |list|
      items = list.element_children.select { |child| child.name == "li" }
      next if items.empty? || items.none? { |item| leading_checkbox_node(item) }

      if items.all? { |item| leading_checkbox_node(item) }
        list.name = "ul"
        list.remove_attribute("start")
        list["data-type"] = "taskList"
        items.each { |item| convert_task_item!(fragment.document, item) }
      else
        split_mixed_list!(fragment.document, list, items)
      end
    end

    fragment.css('input[type="checkbox"]').each do |checkbox|
      checkbox.remove unless converted_task_checkbox?(checkbox)
    end

    fragment.to_html.strip
  end

  def self.split_mixed_list!(document, list, items)
    base_start = list.name == "ol" ? (list["start"].presence&.to_i || 1) : 1
    runs = []

    items.each_with_index do |item, index|
      is_task = !leading_checkbox_node(item).nil?
      if runs.last && runs.last[:task] == is_task
        runs.last[:items] << item
      else
        runs << { task: is_task, start: base_start + index, items: [ item ] }
      end
    end

    runs.each do |run|
      container = if run[:task]
        node = document.create_element("ul")
        node["data-type"] = "taskList"
        node
      else
        node = document.create_element(list.name)
        node["start"] = run[:start].to_s if list.name == "ol" && run[:start] != 1
        node
      end

      run[:items].each do |item|
        convert_task_item!(document, item) if run[:task]
        container.add_child(item)
      end

      list.add_previous_sibling(container)
    end

    list.remove
  end

  def self.leading_checkbox_node(item)
    first = item.element_children.first
    return unless first
    return if preceding_text?(first)

    if first.name == "input" && first["type"] == "checkbox"
      first
    elsif first.name == "p"
      nested = first.element_children.first
      return unless nested && !preceding_text?(nested)

      nested if nested.name == "input" && nested["type"] == "checkbox"
    end
  end

  def self.preceding_text?(node)
    sibling = node.previous_sibling
    while sibling
      return true if sibling.text? && !sibling.content.strip.empty?

      sibling = sibling.previous_sibling
    end
    false
  end

  def self.converted_task_checkbox?(checkbox)
    label = checkbox.parent
    return false unless label&.element? && label.name == "label"

    item = label.parent
    item&.element? && item.name == "li" && item["data-type"] == "taskItem"
  end

  def self.convert_task_item!(document, item)
    checkbox = leading_checkbox_node(item)
    checked = checkbox.key?("checked")

    next_sibling = checkbox.next_sibling
    if next_sibling&.text?
      next_sibling.content = next_sibling.content.sub(/\A /, "")
    end
    checkbox.remove

    item["data-type"] = "taskItem"
    item["data-checked"] = checked ? "true" : "false"

    label = document.create_element("label")
    input = document.create_element("input", type: "checkbox")
    input["checked"] = "checked" if checked
    label.add_child(input)
    label.add_child(document.create_element("span"))

    wrapper = document.create_element("div")
    inline_buffer = []

    flush_inline = lambda do
      while inline_buffer.first&.text? && inline_buffer.first.content.strip.empty?
        inline_buffer.shift
      end
      while inline_buffer.last&.text? && inline_buffer.last.content.strip.empty?
        inline_buffer.pop
      end
      return if inline_buffer.empty?

      if inline_buffer.last&.text?
        inline_buffer.last.content = inline_buffer.last.content.sub(/\r?\n\z/, "")
      end

      paragraph = document.create_element("p")
      inline_buffer.each { |node| paragraph.add_child(node) }
      wrapper.add_child(paragraph)
      inline_buffer.clear
    end

    item.children.to_a.each do |child|
      if child.element? && BLOCK_ELEMENTS.include?(child.name)
        flush_inline.call
        wrapper.add_child(child)
      else
        inline_buffer << child
      end
    end
    flush_inline.call
    wrapper.add_child(document.create_element("p")) if wrapper.element_children.empty?

    item.add_child(label)
    item.add_child(wrapper)
  end

  private_class_method :normalize_task_lists, :split_mixed_list!, :leading_checkbox_node,
    :preceding_text?, :converted_task_checkbox?, :convert_task_item!

  # Converts inline Markdown to an HTML fragment (no wrapping <p>). Returns nil
  # when the input produces block elements (headings, lists, quotes, code fences,
  # multiple paragraphs) or non-inline elements such as images.
  def self.to_inline_html(text)
    raw = text.to_s
    return "" if raw.empty?
    return raw if raw.strip.empty?

    leading = raw[/\A[ \t]*/]
    trailing = raw[/[ \t]*\z/]
    fragment = Loofah.html5_fragment(to_html(raw.strip, document: true))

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
    when "table"
      rendered = table(node)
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
      checked = task_item_state(node, item)
      if !checked.nil?
        marker = checked ? "- [x] " : "- [ ] "
        indent = "  "
      else
        marker = node.name == "ol" ? "#{start + index}. " : "- "
        indent = " " * marker.length
      end

      content = list_item_content(item, task_item: !checked.nil?)
      if content.empty?
        next if checked.nil?
        next marker.rstrip
      end

      lines = content.lines(chomp: true)
      first = "#{marker}#{lines.first}"
      rest = lines.drop(1).map { |line| line.empty? ? "" : "#{indent}#{line}" }
      ([ first ] + rest).join("\n")
    end.join("\n")
  end

  def list_item_content(item, task_item: false)
    parts = []
    inline = +""

    item.children.each do |child|
      next if task_item && (checkbox_input?(child) || checkbox_label?(child))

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

  def table(node)
    rows = table_rows(node)
    return "" if rows.empty?

    parsed_rows = rows.filter_map do |row|
      cells = row.element_children.select { |child| %w[th td].include?(child.name) }
      next if cells.empty?

      [ cells, cells.flat_map do |cell|
        span = [ [ cell["colspan"].to_i, 1 ].max, 100 ].min
        [ table_cell_text(cell) ] + Array.new(span - 1, "")
      end ]
    end
    return "" if parsed_rows.empty?

    matrix = parsed_rows.map(&:last)
    width = matrix.map(&:size).max
    return "" if width.nil? || width.zero?

    matrix.each { |row| row.fill("", row.size...width) }

    alignments = parsed_rows.first.first.flat_map do |cell|
      span = [ [ cell["colspan"].to_i, 1 ].max, 100 ].min
      Array.new(span, table_alignment(cell))
    end
    alignments.fill("---", alignments.size...width)

    lines = [
      "| #{matrix.first.join(" | ")} |",
      "| #{alignments.first(width).join(" | ")} |"
    ]
    matrix.drop(1).each do |row|
      lines << "| #{row.join(" | ")} |"
    end
    lines.join("\n")
  end

  def table_rows(node)
    node.element_children.flat_map do |child|
      if child.name == "tr"
        [ child ]
      elsif %w[thead tbody tfoot].include?(child.name)
        child.element_children.select { |row| row.name == "tr" }
      else
        []
      end
    end
  end

  def table_cell_text(cell)
    table_cell_blocks(cell.children)
      .map { |part| part.tr("\n", " ").squeeze(" ").strip }
      .reject(&:empty?)
      .join("; ")
      .gsub(/(\\*)\|/) { "#{$1 * 2}\\|" }
  end

  def table_cell_blocks(nodes)
    result = []
    inline = +""

    nodes.each do |node|
      if node.element? && block?(node)
        flush_inline(result, inline)
        inline = +""
        result.concat(table_cell_block(node))
      else
        inline << inline_text(node)
      end
    end

    flush_inline(result, inline)
    result
  end

  def table_cell_block(node)
    case node.name
    when "pre"
      code_node = node.element_children.find { |child| child.name == "code" }
      text = (code_node || node).text.gsub(/\s+/, " ").strip
      text.empty? ? [] : [ inline_code(text) ]
    when "ul", "ol"
      node.element_children.select { |child| child.name == "li" }.flat_map do |item|
        checked = task_item_state(node, item)
        item_nodes = checked.nil? ? item.children : item.children.reject { |child| checkbox_input?(child) || checkbox_label?(child) }
        parts = table_cell_blocks(item_nodes)
        if !checked.nil?
          prefix = checked ? "[x]" : "[ ]"
          parts.empty? ? [ prefix ] : [ "#{prefix} #{parts.first}", *parts.drop(1) ]
        else
          parts
        end
      end
    when "hr"
      []
    else
      table_cell_blocks(node.children)
    end
  end

  def table_alignment(cell)
    case cell["align"].to_s.strip.downcase
    when "left" then ":---"
    when "center" then ":---:"
    when "right" then "---:"
    else "---"
    end
  end

  def task_item_state(list_node, item)
    if item["data-type"] == "taskItem" || list_node["data-type"] == "taskList"
      return item["data-checked"].to_s.downcase == "true" if item.key?("data-checked")

      checkbox = leading_task_checkbox(item)
      return checkbox ? checkbox.key?("checked") : false
    end

    checkbox = leading_task_checkbox(item)
    checkbox.key?("checked") if checkbox
  end

  def leading_task_checkbox(item)
    first = item.element_children.first
    return unless first

    if checkbox_input?(first)
      first
    elsif checkbox_label?(first)
      first.at_css('input[type="checkbox"]')
    elsif first.name == "p"
      nested = first.element_children.first
      nested if checkbox_input?(nested)
    end
  end

  def checkbox_input?(node)
    node&.element? && node.name == "input" && node["type"] == "checkbox"
  end

  def checkbox_label?(node)
    node&.element? && node.name == "label" && node.at_css('input[type="checkbox"]').present?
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
    when "input"
      ""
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
