# frozen_string_literal: true

module Mcp
  # Plain text as the HTML a rich text field takes, the way the dobase CLI
  # writes it (`command.Paragraphs`): a blank line starts a paragraph, a line
  # break stays one, and addresses become links.
  module Text
    URL = %r{\bhttps?://[^\s<>"]+}i
    TRAILING = %w[. , ; : ! ? ' "].freeze

    def self.paragraphs(text)
      text.to_s.chomp.split("\n", -1).map(&:rstrip)
        .chunk_while { |line, following| line.present? && following.present? }
        .reject { |lines| lines.all?(&:blank?) }
        .map { |lines| "<p>#{lines.map { link(it) }.join("<br>")}</p>" }
        .join
    end

    # `attributes` go on every link besides its href (a mail read here opens them elsewhere)
    def self.link(line, attributes: "")
      # Text and addresses in turn
      line.split(/(#{URL})/).each_with_index.map do |part, index|
        url = trim(part) if index.odd?
        next ERB::Util.html_escape(part) if url.nil? || url.end_with?("://")

        address = ERB::Util.html_escape(url)
        %(<a#{attributes} href="#{address}">#{address}</a>#{ERB::Util.html_escape(part[url.length..])})
      end.join
    end

    # Punctuation that ends a sentence isn't part of an address, nor is a ")"
    # that closes a bracket opened before it
    def self.trim(url)
      unopened = url.count(")") - url.count("(")
      length = url.length
      url.reverse.each_char do |last|
        break unless TRAILING.include?(last) || (last == ")" && unopened.positive?)

        unopened -= 1 if last == ")"
        length -= 1
      end
      url[0, length]
    end
  end
end
