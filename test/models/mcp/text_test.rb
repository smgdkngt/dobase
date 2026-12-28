# frozen_string_literal: true

require "test_helper"

# The same HTML the dobase CLI writes for plain text (command.Paragraphs)
class Mcp::TextTest < ActiveSupport::TestCase
  test "blank lines make paragraphs and line breaks stay" do
    assert_equal "<p>One<br>two</p><p>Three</p>", Mcp::Text.paragraphs("One\ntwo\n\n\nThree\n")
  end

  test "text is escaped" do
    assert_equal "<p>a &lt;b&gt; &amp; c</p>", Mcp::Text.paragraphs("a <b> & c")
  end

  test "addresses become links, without the punctuation after them" do
    assert_equal %(<p>See <a href="https://example.com/a?b=1">https://example.com/a?b=1</a>.</p>),
      Mcp::Text.paragraphs("See https://example.com/a?b=1.")
    assert_equal %(<p>(see <a href="https://example.com">https://example.com</a>)</p>),
      Mcp::Text.paragraphs("(see https://example.com)")
    assert_equal %(<p><a href="https://en.wikipedia.org/wiki/Rails_(software)">https://en.wikipedia.org/wiki/Rails_(software)</a></p>),
      Mcp::Text.paragraphs("https://en.wikipedia.org/wiki/Rails_(software)")
  end

  test "an address that goes on in brackets or that there are thousands of is read in one go" do
    Timeout.timeout(2) do
      assert_equal %(<p><a href="http://a.b/">http://a.b/</a>#{")" * 300_000}</p>), Mcp::Text.paragraphs("http://a.b/#{")" * 300_000}")
      assert_equal 20_000, Mcp::Text.link("é http://a.b/c, " * 20_000).scan("<a href").size
    end
    assert_equal %(<a href="http://a.b/(c)">http://a.b/(c)</a>).then { |link| "<p>#{link}.). http:// x</p>" }, Mcp::Text.paragraphs("http://a.b/(c).). http:// x")
  end

  test "a querystring goes along whole, up to the first space or <" do
    feed = "https://bo.example.com/feeds/feed-3ff8.csv?token=AbC123&x=1"
    assert_equal %(<p>So: <a href="#{feed.gsub("&", "&amp;")}">#{feed.gsub("&", "&amp;")}</a> done</p>), Mcp::Text.paragraphs("So: #{feed} done")
    assert_equal %(<p><a href="#{feed.gsub("&", "&amp;")}">#{feed.gsub("&", "&amp;")}</a>&lt;br&gt;</p>), Mcp::Text.paragraphs("#{feed}<br>")
  end

  test "nothing gives nothing" do
    assert_equal "", Mcp::Text.paragraphs("\n\n")
  end
end
