# frozen_string_literal: true

require "test_helper"

class ApplicationHelperTest < ActionView::TestCase
  # The sanitizer leaves < and > as they are inside an attribute, so text that
  # looks like a tag can sit in a title or an alt. These are what someone
  # writing rich text through the API could send.
  HOSTILE = [
    %q(<a href="https://example.com" title="<a onmouseover=alert(1) ">link</a>),
    %q(<img src="https://example.com/a.png" alt="<a onmouseover=alert(1) x=">),
    %q(<img alt="<a href='x'><script>alert(1)</script>" src="https://example.com/a.png">),
    %q(<a href="https://example.com" title="><img src=x onerror=alert(1)>">link</a>),
    %q(<p title="</a><img src=x onerror=alert(1)>">text</p>),
    %q(<p title='" onmouseover="alert(1)'>text</p>)
  ].freeze

  test "links open in a new tab" do
    html = externalize_links(%(<p>See <a href="https://example.com">this</a> and <a href="/here">that</a>.</p>).html_safe)

    links = Nokogiri::HTML5.fragment(html).css("a")
    assert_equal 2, links.size
    links.each do |link|
      assert_equal "_blank", link["target"]
      assert_equal "noopener", link["rel"]
    end
    assert_predicate html, :html_safe?
  end

  test "a link's own target and rel are replaced, not doubled" do
    html = externalize_links(%(<a href="https://example.com" target="_self" rel="opener">this</a>).html_safe)

    link = Nokogiri::HTML5.fragment(html).at_css("a")
    assert_equal %w[href rel target], link.attribute_nodes.map(&:name).sort
    assert_equal "_blank", link["target"]
    assert_equal "noopener", link["rel"]
  end

  test "nothing comes back for nothing" do
    assert_nil externalize_links(nil)
    assert_equal "", externalize_links("")
  end

  test "text inside an attribute that looks like a tag stays text" do
    HOSTILE.each do |hostile|
      sanitized = sanitize(hostile)
      result = externalize_links(sanitized)

      assert_equal shape(sanitized, ignoring: %w[target rel]), shape(result, ignoring: %w[target rel]), "for #{hostile}"
      assert_equal text_attributes(sanitized), text_attributes(result), "for #{hostile}"
    end
  end

  test "rich text renders no element or attribute its author hid in an attribute" do
    HOSTILE.each do |hostile|
      rendered = ActionText::RichText.new(name: "body", body: hostile).to_s
      fragment = Nokogiri::HTML5.fragment(rendered)

      assert_empty fragment.css("script"), "for #{hostile}"
      fragment.css("*").each do |node|
        assert_empty node.attribute_nodes.map(&:name) - %w[class href src alt title target rel], "for #{hostile}"
      end
      # Each of them is one element, whatever its attributes say
      assert_equal 1, fragment.css("a, img, p, span").size, "for #{hostile}"
    end
  end

  test "session device labels include browser and platform" do
    assert_equal "Google Chrome on macOS", session_device_label("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/135.0.0.0 Safari/537.36")
    assert_equal "Safari on iPhone", session_device_label("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1")
    assert_equal "Safari on iPad", session_device_label("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1")
    assert_equal "Mozilla Firefox on Linux", session_device_label("Mozilla/5.0 (X11; Linux x86_64; rv:144.0) Gecko/20100101 Firefox/144.0")
    assert_equal "Microsoft Edge on Windows", session_device_label("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/135.0.0.0 Safari/537.36 Edg/135.0.0.0")
    assert_equal "Opera on Windows", session_device_label("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/135.0.0.0 Safari/537.36 OPR/117.0.0.0")
    assert_equal "Google Chrome on Android", session_device_label("Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 Chrome/135.0.0.0 Mobile Safari/537.36")
    assert_equal "Google Chrome on ChromeOS", session_device_label("Mozilla/5.0 (X11; CrOS x86_64 14541.0.0) AppleWebKit/537.36 Chrome/135.0.0.0 Safari/537.36")
    assert_equal "Unknown browser", session_device_label(nil)
  end

  test "device_icon picks smartphone, tablet, or monitor" do
    assert_equal "smartphone", device_icon("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)")
    assert_equal "smartphone", device_icon("Mozilla/5.0 (Linux; Android 15) Mobile")
    assert_equal "tablet", device_icon("Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X)")
    assert_equal "monitor", device_icon("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)")
    assert_equal "monitor", device_icon(nil)
  end

  test "format_hotkey_label formats single keys, alternatives, and modifiers" do
    assert_equal "c", format_hotkey_label("c")
    assert_equal "#", format_hotkey_label("#,Shift+#")
    assert_equal "Ctrl+←", format_hotkey_label("Mod+ArrowLeft")
    assert_nil format_hotkey_label(nil)
  end

  test "components/button puts hotkey into title automatically without duplicating existing hints" do
    html = render("components/button", text: "Compose", data: { controller: "hotkey", hotkey: "c" })
    button = Nokogiri::HTML5.fragment(html).at_css("button")
    assert_equal "Compose (c)", button["title"]

    explicit = render("components/button", text: "Undo", title: "Undo (z)", data: { controller: "hotkey", hotkey: "z" })
    assert_equal "Undo (z)", Nokogiri::HTML5.fragment(explicit).at_css("button")["title"]

    plain_title = render("components/button", text: "Reply", title: "Reply to sender", data: { controller: "hotkey", hotkey: "r" })
    assert_equal "Reply to sender (r)", Nokogiri::HTML5.fragment(plain_title).at_css("button")["title"]
  end

  private

  # Every element with the names of its attributes, in document order
  def shape(html, ignoring: [])
    Nokogiri::HTML5.fragment(html.to_s).css("*").map do |node|
      [ node.name, node.attribute_nodes.map(&:name).sort - ignoring ]
    end
  end

  def text_attributes(html)
    Nokogiri::HTML5.fragment(html.to_s).css("*").map { |node| [ node["title"], node["alt"] ] }
  end
end
