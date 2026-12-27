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
    assert_nil Markdown.to_inline_html("- [ ] task")
    assert_nil Markdown.to_inline_html("| A | B |\n| --- | --- |\n| 1 | 2 |")
  end

  test "to_html keeps tables and task lists off by default and enables them for documents" do
    md = <<~MD
      | Name | Status |
      | --- | --- |
      | API | **Ready** |

      - [ ] Draft spec
      - [x] Ship **code**
        - [ ] Follow up
    MD

    default_html = Markdown.to_html(md)
    assert_not_includes default_html, "<table"
    assert_not_includes default_html, 'data-type="taskList"'
    assert_not_includes default_html, 'type="checkbox"'
    assert_includes default_html, "| Name | Status |"
    assert_includes default_html, "<li>[ ] Draft spec</li>"

    html = Markdown.to_html(md, document: true)
    fragment = Nokogiri::HTML5.fragment(html)

    assert_equal %w[Name Status], fragment.css("table thead th").map(&:text)
    assert_equal %w[API Ready], fragment.css("table tbody td").map(&:text)
    assert_equal "Ready", fragment.at_css("table tbody td strong").text

    top_list = fragment.at_css('ul[data-type="taskList"]')
    assert top_list
    top_items = top_list.xpath('./li[@data-type="taskItem"]')
    assert_equal 2, top_items.size
    assert_equal "false", top_items[0]["data-checked"]
    assert_not top_items[0].at_css('input[type="checkbox"]').key?("checked")
    assert_equal "Draft spec", top_items[0].at_css("> div > p").text

    assert_equal "true", top_items[1]["data-checked"]
    assert top_items[1].at_css('input[type="checkbox"]').key?("checked")
    assert_equal "Ship code", top_items[1].at_css("> div > p").text
    assert_equal "code", top_items[1].at_css("> div > p strong").text

    nested_item = top_items[1].at_css('ul[data-type="taskList"] > li[data-type="taskItem"]')
    assert nested_item
    assert_equal "false", nested_item["data-checked"]
    assert_equal "Follow up", nested_item.at_css("> div > p").text
  end

  test "to_html for documents converts ordered and mixed task lists and strips unconverted checkboxes" do
    ordered = Markdown.to_html("1. [ ] First\n2. [x] Second", document: true)
    ordered_fragment = Nokogiri::HTML5.fragment(ordered)
    assert_empty ordered_fragment.css("ol")
    ordered_items = ordered_fragment.css('ul[data-type="taskList"] > li[data-type="taskItem"]')
    assert_equal %w[false true], ordered_items.map { |item| item["data-checked"] }
    assert_equal %w[First Second], ordered_items.map { |item| item.at_css("> div > p").text }

    mixed_ul = Markdown.to_html("- [ ] Task one\n- Plain item\n- [x] Task two", document: true)
    mixed_ul_fragment = Nokogiri::HTML5.fragment(mixed_ul)
    lists = mixed_ul_fragment.element_children
    assert_equal 3, lists.size
    assert_equal "taskList", lists[0]["data-type"]
    assert_equal "Task one", lists[0].at_css('li[data-type="taskItem"][data-checked="false"] > div > p').text
    assert_equal "ul", lists[1].name
    assert_nil lists[1]["data-type"]
    assert_equal "Plain item", lists[1].at_css("li").text
    assert_equal "taskList", lists[2]["data-type"]
    assert_equal "Task two", lists[2].at_css('li[data-type="taskItem"][data-checked="true"] > div > p').text

    mixed_ol = Markdown.to_html("1. [ ] First task\n2. Plain step\n3. [x] Third task\n4. Fourth step", document: true)
    mixed_ol_fragment = Nokogiri::HTML5.fragment(mixed_ol)
    ol_lists = mixed_ol_fragment.element_children
    assert_equal 4, ol_lists.size
    assert_equal "taskList", ol_lists[0]["data-type"]
    assert_equal "ol", ol_lists[1].name
    assert_equal "2", ol_lists[1]["start"]
    assert_equal "Plain step", ol_lists[1].at_css("li").text
    assert_equal "taskList", ol_lists[2]["data-type"]
    assert_equal "ol", ol_lists[3].name
    assert_equal "4", ol_lists[3]["start"]
    assert_equal "Fourth step", ol_lists[3].at_css("li").text

    # Unconverted checkbox inputs anywhere else are stripped
    cleaned = Markdown.send(
      :normalize_task_lists,
      '<p><input type="checkbox" disabled> stray</p><ul><li>text <input type="checkbox" disabled> mid</li></ul>'
    )
    cleaned_fragment = Nokogiri::HTML5.fragment(cleaned)
    assert_empty cleaned_fragment.css('input[type="checkbox"]')
    assert_includes cleaned, "stray"
    assert_includes cleaned, "mid"
  end

  test "from_html converts editor and standard tables and task lists to GFM" do
    html = <<~HTML
      <table>
        <tbody>
          <tr><th><p>Feature</p></th><th align="center"><p>Owner</p></th><th align="right"><p>Count</p></th></tr>
          <tr><td><p>Tables | GFM</p></td><td><p><strong>Alice</strong></p></td><td><p>3</p></td></tr>
          <tr><td colspan="2"><p>Combined</p></td><td><p>1</p></td></tr>
        </tbody>
      </table>
      <ul data-type="taskList">
        <li data-type="taskItem" data-checked="false">
          <label><input type="checkbox"><span></span></label>
          <div>
            <p>Parent task</p>
            <ul data-type="taskList">
              <li data-type="taskItem" data-checked="true">
                <label><input type="checkbox" checked="checked"><span></span></label>
                <div><p>Nested done</p></div>
              </li>
            </ul>
          </div>
        </li>
        <li data-type="taskItem" data-checked="true">
          <label><input type="checkbox" checked="checked"><span></span></label>
          <div><p>Top done</p></div>
        </li>
      </ul>
      <ul>
        <li><input type="checkbox" disabled> Plain unchecked</li>
        <li><input type="checkbox" checked disabled> Plain checked</li>
      </ul>
    HTML

    expected = <<~MD.strip
      | Feature | Owner | Count |
      | --- | :---: | ---: |
      | Tables \\| GFM | **Alice** | 3 |
      | Combined |  | 1 |

      - [ ] Parent task
        - [x] Nested done
      - [x] Top done

      - [ ] Plain unchecked
      - [x] Plain checked
    MD

    assert_equal expected, Markdown.from_html(html)
  end

  test "from_html flattens complex table cells with semicolons and no fences and keeps empty task items" do
    html = <<~HTML
      <table>
        <thead>
          <tr><th>Topic</th><th>Details</th></tr>
        </thead>
        <tbody>
          <tr>
            <td><p>Checklist</p><ul><li>First</li><li>Second</li></ul></td>
            <td><p>Run</p><pre><code class="language-ruby">puts 1\nputs 2</code></pre></td>
          </tr>
          <tr>
            <td><p>Para one</p><p>Para two</p></td>
            <td><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked><span></span></label><div><p>Done</p></div></li><li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Todo</p></div></li></ul></td>
          </tr>
        </tbody>
      </table>
      <ul data-type="taskList">
        <li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p></p></div></li>
        <li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p></p></div></li>
        <li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Write release notes</p></div></li>
      </ul>
    HTML

    expected = <<~MD.strip
      | Topic | Details |
      | --- | --- |
      | Checklist; First; Second | Run; `puts 1 puts 2` |
      | Para one; Para two | [x] Done; [ ] Todo |

      - [ ]
      - [x]
      - [ ] Write release notes
    MD

    md = Markdown.from_html(html)
    assert_equal expected, md
    assert_not_includes md, "```"
  end

  test "tables and nested task lists round-trip cleanly through HTML" do
    md = <<~MD.strip
      | Name | Role |
      | --- | --- |
      | Alice | Dev |
      | Bob | Ops |

      - [ ] Plan rollout
        - [x] Write docs
        - [ ] Notify team
      - [x] Merge patch
      - [ ]
    MD

    assert_equal md, Markdown.from_html(Markdown.to_html(md, document: true))
  end

  test "a cell with a backslash before a pipe stays one cell" do
    html = "<table><tr><th>Pattern</th><th>Use</th></tr><tr><td>a\\|b</td><td>grep</td></tr></table>"
    cells = Nokogiri::HTML5.fragment(Markdown.to_html(Markdown.from_html(html), document: true)).css("tbody td").map(&:text)

    assert_equal [ "a\\|b", "grep" ], cells
  end
end
