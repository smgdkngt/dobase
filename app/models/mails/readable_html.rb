# frozen_string_literal: true

module Mails
  # The HTML of a mail as the reading pane shows it, in a sandboxed frame that runs no
  # scripts, with its pictures linked from it (ReadableHtml.from); and as a quote
  # carries it along (Mails::Quote). Only elements and attributes that lay out text are kept.
  class ReadableHtml
    TAGS = %w[
      p br div span a strong b em i u s strike del ins q cite tt big nobr wbr
      ul ol li h1 h2 h3 h4 h5 h6 blockquote pre code
      table thead tbody tfoot tr th td caption col colgroup
      img hr center font
      header footer section article figure figcaption
      abbr address details summary mark small sub sup dl dt dd
      style
    ].freeze

    ATTRIBUTES = %w[
      href alt title src
      style class id dir lang
      width height align valign nowrap
      bgcolor background color border face size
      cellpadding cellspacing colspan rowspan start type
    ].freeze

    # Mail is laid out with each element's own CSS. Cleaning it the way web pages are would
    # drop background images, rounded corners and more, and leave a signature's white text
    # on white. The frame runs no scripts, and until the reader allows images its CSP keeps
    # the url()s from loading, so the CSS stays, without the old script hooks of IE and Firefox.
    class Scrubber < Rails::HTML::PermitScrubber
      SCRIPT_HOOKS = /expression\s*\(|javascript\s*:|-moz-binding|behavior\s*:/i

      # What stands where a hook was, so that what was around it isn't joined into something else
      def self.without_hooks(css) = css.gsub(SCRIPT_HOOKS, "_")

      def initialize
        super
        self.tags = TAGS
        self.attributes = ATTRIBUTES
      end

      private

      # A picture the mail carries along keeps its link to it
      def scrub_attribute(node, attr_node)
        return if attr_node.node_name == "src" && attr_node.value.match?(/\A\s*cid:/i)

        super
      end

      def scrub_css_attribute(node)
        style = node.attributes["style"]
        style.value = self.class.without_hooks(style.value) if style
      end
    end

    # Cleaned with its cid: links, which the block then turns into the address of each
    # picture. Never the pictures themselves: a thread of replies carries every screenshot
    # again, and as data: URLs they made a page of 20 MB that took six seconds to draw.
    def self.from(message, &image_url)
      message.body_html_with_image_urls(new(message.body_html).to_s, &image_url)
    end

    def initialize(html)
      @html = html
    end

    def to_s
      fragment = BoundedHtml.fragment(@html)
      # Scrubbing drops elements it doesn't allow but keeps their text, which for these isn't
      # meant to be read (like the JSON-LD in GitHub's notifications)
      styles, unread = self.class.elements(fragment, "script", "template", "title", "style").partition { |element| element.name == "style" }
      unread.each(&:remove)
      styles.each { |style| style.content = Scrubber.without_hooks(style.content) }
      fragment.scrub!(Scrubber.new)
      # A stylesheet is written out as it is, so it can only hold what stays inside it
      styles.each { |style| style.remove if style.content.match?(%r{</style}i) }
      fragment.to_html
    end

    # Cleaned HTML without its pictures from outside: the image elements stay, with nothing to load
    def self.without_remote_images(html)
      fragment = Loofah.html5_fragment(html)
      elements(fragment, "img").each do |image|
        next unless image["src"]&.match?(%r{\A\s*https?://}i)

        image.remove_attribute("src")
        image["data-blocked-src"] = ""
      end
      fragment.to_html
    end

    # In one walk: looking them up with a selector takes ever longer the more of them there are
    def self.elements(fragment, *names)
      found = []
      fragment.traverse { |node| found << node if node.element? && names.include?(node.name) }
      found
    end
  end
end
