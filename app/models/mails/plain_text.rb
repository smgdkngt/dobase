# frozen_string_literal: true

module Mails
  # The text part of an HTML mail, the way mail programs write one: a blank line
  # between paragraphs, "- " and "1. " before list items and "> " before quoted lines.
  class PlainText
    BLOCKS = %w[
      p div h1 h2 h3 h4 h5 h6 section article header footer main aside nav address center
      figure figcaption details summary dl dt dd table thead tbody tfoot tr td th caption form fieldset
    ].freeze

    # A quote, a list and a block inside inline content are each written out as text and gone
    # through again by what they are in. Nested deeper than anyone writes, they are plain
    # paragraphs, so that the time a mail takes goes by its length.
    MAX_REWRITES = 25

    # With `links: true` (mail that goes out) a link on words of its own is followed
    # by where it goes, as Mail.app writes it: "the feed <https://example.com/feed>"
    def self.from_html(html, links: false)
      new(html, links:).to_s
    end

    def initialize(html, links: false)
      @links = links
      # What goes out is what someone wrote here, and goes whole
      @fragment = links ? Loofah.html5_fragment(html.to_s) : BoundedHtml.fragment(html)
      @fragment.css("style, script, title, head").each(&:remove)
      @rewrites = 0
    end

    def to_s
      blocks(@fragment.children).join("\n\n")
    end

    private

    # The children as paragraphs of text; inline content between blocks makes one of its own
    def blocks(nodes)
      paragraphs = []
      inline = +""

      nodes.each do |node|
        if node.element? && block?(node)
          paragraphs << squish(inline)
          inline = +""
          paragraphs.concat(block(node))
        else
          inline << inline_text(node)
        end
      end

      (paragraphs << squish(inline)).reject(&:empty?)
    end

    def block?(node)
      BLOCKS.include?(node.name) || %w[blockquote ul ol pre hr].include?(node.name)
    end

    def block(node)
      case node.name
      when "blockquote", "ul", "ol"
        rewriting { rewritten_block(node) } || node.children.flat_map { |child| child.name == "li" ? blocks(child.children) : blocks([ child ]) }
      when "pre"
        [ node.text.rstrip ]
      when "hr"
        [ "---" ]
      else
        blocks(node.children)
      end
    end

    # nil when what is in the block would be gone through once too often
    def rewriting
      return if @rewrites >= MAX_REWRITES

      @rewrites += 1
      begin
        yield
      ensure
        @rewrites -= 1
      end
    end

    def rewritten_block(node)
      case node.name
      when "blockquote"
        quoted = blocks(node.children).join("\n\n")
        [ quoted.lines(chomp: true).map { |line| line.empty? ? ">" : "> #{line}" }.join("\n") ]
      else
        [ list(node) ]
      end
    end

    def list(node)
      items = node.element_children.select { |child| child.name == "li" }
      items.each_with_index.map do |item, index|
        marker = node.name == "ol" ? "#{index + 1}. " : "- "
        text = blocks(item.children).join("\n")
        marker + text.lines(chomp: true).join("\n#{" " * marker.length}")
      end.join("\n")
    end

    def inline_text(node)
      if node.text?
        node.text.gsub(/\s+/, " ")
      elsif node.element? && node.name == "br"
        "\n"
      elsif node.element?
        text = node.children.map { |child| node_text(child) }.join
        node.name == "a" ? text + address_after(node, text) : text
      else
        ""
      end
    end

    # A block inside inline content, like a <div> in a <span>, still starts a line
    def node_text(node)
      return inline_text(node) unless node.element? && block?(node)

      text = rewriting { blocks(node.children).join("\n") } || node.xpath(".//text()").map(&:text).join(" ").squish
      "\n#{text}\n"
    end

    def address_after(link, text)
      href = link["href"].to_s.strip
      return "" unless @links && href.match?(%r{\A(https?://|mailto:)}i)

      shown = text.strip
      return "" if [ href, href.delete_prefix("mailto:") ].include?(shown) || href.sub(%r{\Ahttps?://}i, "") == shown

      " <#{href}>"
    end

    def squish(text)
      text.gsub(/ *\n */, "\n").gsub(/\A\s+|\s+\z/, "").squeeze(" ")
    end
  end
end
