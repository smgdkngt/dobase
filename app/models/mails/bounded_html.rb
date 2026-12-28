# frozen_string_literal: true

module Mails
  # The HTML of a mail as elements, with no more of them than a page or a sync can work
  # through: what an element costs doesn't depend on how little it holds. Longer mail is
  # cut and says so with […]. HTML nested deeper than is read is its text alone.
  module BoundedHtml
    MAX_TAGS = 30_000

    def self.fragment(html)
      html = first_part(html.to_s)
      Loofah.html5_fragment(html)
    rescue ArgumentError
      Loofah.html5_fragment("").tap { |empty| empty.add_child(empty.document.create_text_node(html.gsub(/<[^<>]*>/, " ").squish)) }
    end

    def self.first_part(html)
      return html if html.count("<") <= MAX_TAGS

      bytes = html.b
      cut = -1
      (MAX_TAGS + 1).times { cut = bytes.index("<", cut + 1) }
      "#{bytes.byteslice(0, cut).force_encoding(html.encoding).scrub("")}<p>[…]</p>"
    end
    private_class_method :first_part
  end
end
