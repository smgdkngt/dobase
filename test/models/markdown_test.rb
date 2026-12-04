# frozen_string_literal: true

require "test_helper"

class MarkdownTest < ActiveSupport::TestCase
  test "to_html converts common markdown syntax to clean editor HTML" do
    md = <<~MD
      # Heading one

      ## Subheading

      Hello **bold**, *italic*, ~~strike~~, `code`, [Dobase](https://dobase.co) and https://example.com.

      - First
      - Second

      1. Step one
      2. Step two

      > Quoted thought

      ---

      ```ruby
      puts "hi"
      ```
    MD

    html = Markdown.to_html(md)

    assert_includes html, "<h1>Heading one</h1>"
    assert_includes html, "<h2>Subheading</h2>"
    assert_includes html, "<strong>bold</strong>"
    assert_includes html, "<em>italic</em>"
    assert_includes html, "<del>strike</del>"
    assert_includes html, "<code>code</code>"
    assert_includes html, %(<a href="https://dobase.co">Dobase</a>)
    assert_includes html, %(<a href="https://example.com">https://example.com</a>)
    assert_includes html, "<ul>\n<li>First</li>\n<li>Second</li>\n</ul>"
    assert_includes html, "<ol>\n<li>Step one</li>\n<li>Step two</li>\n</ol>"
    assert_includes html, "<blockquote>\n<p>Quoted thought</p>\n</blockquote>"
    assert_includes html, "<hr />"
    assert_includes html, %(<pre><code class="language-ruby">puts &quot;hi&quot;\n</code></pre>)
    assert_not_includes html, "class=\"anchor\""
    assert_not_includes html, "style="
  end

  test "to_html escapes raw HTML and neutralizes javascript links" do
    html = Markdown.to_html("<script>alert(1)</script>\n\n[click](javascript:alert(1))")

    assert_not_includes html, "<script>"
    assert_includes html, "&lt;script&gt;"
    assert_not_includes html, "javascript:"
  end

  test "to_html returns empty string for blank input" do
    assert_equal "", Markdown.to_html(nil)
    assert_equal "", Markdown.to_html("")
    assert_equal "", Markdown.to_html("   \n\t ")
  end

  test "from_html converts headings, formatting, lists, quotes, code and links" do
    html = <<~HTML
      <h1>Title</h1>
      <h2>Section</h2>
      <p>Hello <strong>bold</strong>, <em>italic</em>, <del>gone</del>, <code>x = 1</code>, <a href="https://dobase.co">Dobase</a>, and <a href="https://example.com">https://example.com</a>.</p>
      <ul>
        <li><p>One</p></li>
        <li><p>Two</p><ul><li>Nested</li></ul></li>
      </ul>
      <ol>
        <li>First</li>
        <li>Second</li>
      </ol>
      <blockquote><p>Wise words</p></blockquote>
      <hr>
      <pre><code class="language-rb">puts 1\n</code></pre>
    HTML

    expected = <<~MD.strip
      # Title

      ## Section

      Hello **bold**, *italic*, ~~gone~~, `x = 1`, [Dobase](https://dobase.co), and https://example.com.

      - One
      - Two
        - Nested

      1. First
      2. Second

      > Wise words

      ---

      ```rb
      puts 1
      ```
    MD

    assert_equal expected, Markdown.from_html(html)
  end

  test "from_html handles backticks in inline code and code blocks" do
    assert_equal "``a `b` c``", Markdown.from_html("<p><code>a `b` c</code></p>")
    assert_equal "````\n```\nhi\n```\n````", Markdown.from_html("<pre><code>```\nhi\n```\n</code></pre>")
  end

  test "from_html handles line breaks, mentions, attachments and blank input" do
    assert_equal "", Markdown.from_html(nil)
    assert_equal "", Markdown.from_html("")
    assert_equal "Line one  \nLine two", Markdown.from_html("<p>Line one<br>Line two</p>")
    assert_equal "Hi @Alice", Markdown.from_html(%(<p>Hi <span class="mention" data-id="1">@Alice</span></p>))
    assert_equal "[report.pdf]", Markdown.from_html(%(<p><action-text-attachment filename="report.pdf"></action-text-attachment></p>))
  end

  test "markdown round-trips cleanly through HTML" do
    md = <<~MD.strip
      # Minutes

      ## Decisions

      - Ship the **API**
      - Keep *notes* concise

      > Agreed by all
    MD

    assert_equal md, Markdown.from_html(Markdown.to_html(md))
  end

  test "from_html returns empty string when HTML exceeds Nokogiri depth limit" do
    deep = ("<div>" * 450) + "hello" + ("</div>" * 450)
    assert_equal "", Markdown.from_html(deep)
  end

  test "to_inline_html converts safe inline markdown and rejects block elements" do
    assert_equal "<strong>bold</strong> and <em>italic</em>", Markdown.to_inline_html("**bold** and *italic*")
    assert_equal " <code>x</code> ", Markdown.to_inline_html(" `x` ")
    assert_equal %(<a href="https://dobase.co">Dobase</a>), Markdown.to_inline_html("[Dobase](https://dobase.co)")
    assert_equal "click", Markdown.to_inline_html("[click](javascript:alert(1))")
    assert_equal "&lt;script&gt;alert(1)&lt;/script&gt;", Markdown.to_inline_html("<script>alert(1)</script>")

    assert_nil Markdown.to_inline_html("# Heading")
    assert_nil Markdown.to_inline_html("- list item")
    assert_nil Markdown.to_inline_html("para 1\n\npara 2")
    assert_nil Markdown.to_inline_html("> quote")
    assert_nil Markdown.to_inline_html("![img](https://example.com/a.png)")
  end
end
