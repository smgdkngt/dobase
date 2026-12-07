# frozen_string_literal: true

module Mails
  # The HTML of a mail as it leaves Dobase. Mail programs each have their own idea of
  # how far apart paragraphs are and what a quote looks like, and many ignore <style>,
  # so the spacing the compose editor shows goes along as inline styles.
  class OutgoingHtml
    STYLES = {
      "p" => "margin:0 0 1em 0",
      "ul" => "margin:0 0 1em 0;padding-left:1.5em",
      "ol" => "margin:0 0 1em 0;padding-left:1.5em",
      "blockquote" => "margin:0 0 1em 0;padding-left:1em;border-left:3px solid #d2d2d7;color:#6e6e73"
    }.freeze

    TABLE_CLASS = "mail-table"
    TABLE_STYLE = "border-collapse:collapse"
    CELL_STYLE = "border:1px solid #d2d2d7;padding:4px 8px;vertical-align:top"

    def self.from(html)
      new(html).to_s
    end

    def initialize(html)
      @fragment = Loofah.html5_fragment(html.to_s)
    end

    # Elements that bring their own style, like those in a quoted mail, keep it
    def to_s
      @fragment.css(STYLES.keys.join(", ")).each do |element|
        element["style"] = element["style"].presence || style_for(element)
      end
      # Apple Mail and Thunderbird show a quote as a reply's quote by its type
      @fragment.css("blockquote").each { |quote| quote["type"] ||= "cite" }
      @fragment.css("table.#{TABLE_CLASS}").each { |table| style_table(table) }
      @fragment.to_html
    end

    private

    def style_for(element)
      # Quoted mail, a list's items and a table's cells are written in lines, the way the compose editor shows them
      if element.name == "p" && (%w[li td th].include?(element.parent&.name) || element.ancestors("blockquote").any?)
        "margin:0"
      else
        STYLES[element.name]
      end
    end

    def style_table(table)
      table["style"] = [ table["style"].presence&.delete_suffix(";"), TABLE_STYLE ].compact.join(";") unless table["style"].to_s.include?("border-collapse")
      table.xpath("./tr/td | ./tr/th | ./*/tr/td | ./*/tr/th").each do |cell|
        cell["style"] = cell["style"].presence || CELL_STYLE
      end
    end
  end
end
