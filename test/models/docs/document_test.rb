# frozen_string_literal: true

require "test_helper"

module Docs
  class DocumentTest < ActiveSupport::TestCase
    include ActionCable::TestHelper

    test "belongs to a tool" do
      document = docs_documents(:meeting_notes)
      assert_equal tools(:my_docs), document.tool
    end

    test "validates title presence" do
      document = Docs::Document.new(tool: tools(:my_docs), title: "")
      assert_not document.valid?
      assert_includes document.errors[:title], "can't be blank"
    end

    test "created_by and updated_by are optional" do
      document = docs_documents(:empty_document)
      assert_nil document.created_by
      assert_nil document.updated_by
      assert document.valid?
    end

    test "can be assigned created_by and updated_by" do
      document = docs_documents(:empty_document)
      user = users(:one)

      document.created_by = user
      document.updated_by = user
      document.save!

      document.reload
      assert_equal user, document.created_by
      assert_equal user, document.updated_by
    end

    test "has rich text content" do
      document = docs_documents(:meeting_notes)
      assert_respond_to document, :content
    end

    test "preview_text returns empty string when content is blank" do
      document = docs_documents(:empty_document)
      assert_equal "", document.preview_text
    end

    test "preview_html turns links into spans" do
      document = docs_documents(:empty_document)
      document.content = %(<p>See <a href="https://example.com">this page</a> for more.</p>)

      preview = Nokogiri::HTML5.fragment(document.preview_html)

      assert_empty preview.css("a")
      assert_equal "this page", preview.at_css("span").text
      assert_empty preview.at_css("span").attribute_nodes
      assert_predicate document.preview_html, :html_safe?
    end

    test "preview_html closes what the cut-off left open" do
      document = docs_documents(:empty_document)
      document.content = "<ul>#{"<li><strong>A point worth making</strong></li>" * 100}</ul>"

      preview = document.preview_html

      assert_operator preview.length, :<, 1600
      assert_equal preview, Nokogiri::HTML5.fragment(preview).to_html
      assert preview.end_with?("</ul>")
    end

    test "preview_html is built from raw content without rendering attachment partials" do
      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new("x" * 2048),
        filename: "report.pdf",
        content_type: "application/pdf"
      )
      html = %(<p>Summary</p><action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>)

      en_doc = I18n.with_locale(:en) { tools(:my_docs).documents.create!(title: "EN", content: html) }
      fa_doc = I18n.with_locale(:fa) { tools(:my_docs).documents.create!(title: "FA", content: html) }

      assert_equal en_doc[:preview_html], fa_doc[:preview_html]
      assert_equal "<p>Summary</p>", fa_doc[:preview_html]
      assert_not_includes fa_doc[:preview_html], "action-text-attachment"
      assert_not_includes fa_doc[:preview_html], "figure"
      assert_not_includes fa_doc[:preview_html], "۲"
    end

    # The sanitizer leaves < and > as they are inside an attribute, so a title
    # or an alt can hold text that looks like a tag.
    test "preview_html makes no element or attribute out of text inside an attribute" do
      [
        %q(<a href="https://example.com" title="><img src=x onerror=alert(1)>">link</a>),
        %q(<a href="https://example.com" title="<a onmouseover=alert(1) ">link</a>),
        %q(<img src="https://example.com/a.png" alt="<a onmouseover=alert(1) x=">),
        %q(<img alt="<a href='x'><script>alert(1)</script>" src="https://example.com/a.png">),
        %q(<p title="</a><img src=x onerror=alert(1)>">text</p>),
        %q(<p title='" onmouseover="alert(1)'>text</p>)
      ].each do |hostile|
        document = docs_documents(:empty_document)
        document.content = hostile

        preview = Nokogiri::HTML5.fragment(document.preview_html)

        assert_empty preview.css("script, a"), "for #{hostile}"
        assert_equal 1, preview.css("span, img, p").size, "for #{hostile}"
        preview.css("*").each do |node|
          assert_empty node.attribute_nodes.map(&:name) - %w[class src alt title], "for #{hostile}"
        end
      end
    end

    test "preview_html stays safe wherever the cut-off lands" do
      hostile = %q(<p title="><img src=x onerror=alert(1)>">text</p>)
      document = docs_documents(:empty_document)

      (0..hostile.length).each do |padding|
        document.content = "<p>#{"a" * (1500 - 60 - padding)}</p>#{hostile}"

        preview = Nokogiri::HTML5.fragment(document.preview_html)

        assert_empty preview.css("img"), "with #{padding} characters less"
        assert_empty preview.css("[onerror]"), "with #{padding} characters less"
      end
    end

    test "locked? returns false when not locked" do
      document = docs_documents(:meeting_notes)
      document.locked_by_id = nil
      document.locked_at = nil
      assert_not document.locked?
    end

    test "locked? returns true when recently locked" do
      document = docs_documents(:meeting_notes)
      document.locked_by = users(:one)
      document.locked_at = 1.minute.ago
      assert document.locked?
    end

    test "locked? returns false when lock expired" do
      document = docs_documents(:meeting_notes)
      document.locked_by = users(:one)
      document.locked_at = 10.minutes.ago
      assert_not document.locked?
    end

    test "edited_at is when the content last changed, not when the lock was taken" do
      document = docs_documents(:project_plan)
      edited_at = document.last_edited_at
      document.update!(locked_by: users(:one), locked_at: Time.current)

      assert_equal edited_at, document.edited_at
      assert_operator document.updated_at, :>, document.edited_at
    end

    test "edited_at falls back to updated_at for documents never edited" do
      document = docs_documents(:empty_document)

      assert_equal document.updated_at, document.edited_at
    end
    test "ordered lists the most recently edited documents first" do
      tool = tools(:my_docs)
      edited = tool.documents.create!(title: "Edited", created_by: users(:one), last_edited_at: 1.minute.ago)
      touched = tool.documents.create!(title: "Only touched", created_by: users(:one), last_edited_at: 1.day.ago)
      touched.touch

      assert_equal [ edited, touched ], tool.documents.ordered.where(id: [ edited, touched ]).to_a
    end

    test "throwing the shared copy away starts a new one and tells the open editors" do
      document = docs_documents(:meeting_notes)
      document.updates.create!(data: "\x01")

      assert_broadcast_on(DocumentSyncChannel.broadcasting_for(document), type: "replaced", generation: 1) do
        assert_difference -> { document.reload.shared_copy_generation }, 1 do
          document.reset_shared_copy!
        end
      end

      assert_empty document.updates
    end

    test "throwing the shared copy away doesn't count as an edit" do
      document = docs_documents(:empty_document)

      assert_no_changes -> { document.reload.edited_at } do
        document.reset_shared_copy!
      end
    end

    test "trash! sets trashed_at, clears edit lock, and hides the document from active scope" do
      document = docs_documents(:meeting_notes)
      document.update!(locked_by: users(:one), locked_at: Time.current)

      document.trash!

      assert document.trashed?
      assert_nil document.locked_by_id
      assert_nil document.locked_at
      assert_not_includes Docs::Document.active, document
      assert_includes Docs::Document.trashed, document
    end

    test "restore! clears trashed_at and returns the document to active scope" do
      document = docs_documents(:meeting_notes)
      document.trash!

      document.restore!

      assert_not document.trashed?
      assert_includes Docs::Document.active, document
      assert_not_includes Docs::Document.trashed, document
    end

    test "saving content stores preview, preview_html, and word_count" do
      document = tools(:my_docs).documents.create!(
        title: "Standup",
        content: %(<p>Agenda: ship <a href="https://example.com">the API</a> today</p>)
      )

      document.reload
      assert_equal "Agenda: ship the API today", document[:preview]
      assert_equal "standup", document[:search_title]
      assert_equal "agenda: ship the api today", document[:search_text]
      assert_equal 5, document.word_count
      assert_includes document[:preview_html], "<span>the API</span>"
      assert_not_includes document[:preview_html], "<a "

      assert_no_queries do
        assert_equal "Agenda: ship the API today", document.preview_text
        assert_equal "Agenda: ship...", document.preview_text(length: 15)
        assert_includes document.preview_html, "<span>the API</span>"
      end
    end

    test "clearing content clears stored preview and resets word_count" do
      document = tools(:my_docs).documents.create!(title: "Draft", content: "<p>Some words here</p>")
      assert_equal 3, document.word_count

      document.update!(content: "")
      document.reload

      assert_equal "", document[:preview]
      assert_equal "", document[:preview_html]
      assert_equal "", document[:search_text]
      assert_equal 0, document.word_count
    end

    test "updating title keeps stored preview and word_count without loading content" do
      document = tools(:my_docs).documents.create!(title: "Draft", content: "<p>Keep this preview</p>")
      reloaded = Docs::Document.find(document.id)

      reloaded.update!(title: "Final")

      assert_not reloaded.association(:rich_text_content).loaded?
      assert_equal "Keep this preview", reloaded.reload[:preview]
      assert_equal "final", reloaded[:search_title]
      assert_equal "keep this preview", reloaded[:search_text]
      assert_equal 3, reloaded.word_count
    end

    test "search matches title and content words, quoted phrases, and escapes wildcards" do
      tool = tools(:my_docs)
      one = tool.documents.create!(title: "Quarterly Review", content: "<p>Budget reached 100% of target_goal</p>")
      two = tool.documents.create!(title: "Weekly Standup", content: "<p>Shipped quarterly release notes</p>")

      assert_equal [ one ], tool.documents.search("Quarterly Review").to_a
      assert_equal [ one ], tool.documents.search("quarterly budget").to_a
      assert_equal [ one ], tool.documents.search('"100% of target_goal"').to_a
      assert_empty tool.documents.search("targetXgoal").to_a
      assert_equal [ two ], tool.documents.search("release notes").to_a
      assert_equal tool.documents.count, tool.documents.search("   ").count
    end

    test "search ignores HTML markup, matches escaped entities, and folds Unicode case" do
      tool = tools(:my_docs)
      tool.documents.destroy_all
      doc = tool.documents.create!(
        title: "Überblick",
        content: %(<p>Q&amp;A about <strong>ÜBER</strong> <a href="https://example.com">link</a></p>)
      )

      assert_empty tool.documents.search("strong").to_a
      assert_empty tool.documents.search("href").to_a
      assert_equal [ doc ], tool.documents.search("Q&A").to_a
      assert_equal [ doc ], tool.documents.search("q&a").to_a
      assert_equal [ doc ], tool.documents.search("über").to_a
      assert_equal [ doc ], tool.documents.search("ÜBER").to_a
      assert_equal [ doc ], tool.documents.search("überblick").to_a
      assert_equal [ doc ], tool.documents.search("ÜBERBLICK").to_a
    end

    test "search still finds unbackfilled documents until the backfill job runs" do
      tool = tools(:my_docs)
      doc = tool.documents.create!(title: "Legacy Note", content: "<p>Unique legacy body phrase</p>")
      doc.update_columns(preview: nil, preview_html: nil, search_title: nil, search_text: nil)

      assert_equal [ doc ], tool.documents.search("legacy body").to_a
      assert_equal [ doc ], tool.documents.search("Legacy Note").to_a
    end

    test "stale_since? compares updated_at at millisecond precision" do
      document = docs_documents(:meeting_notes)

      assert_not document.stale_since?(Time.iso8601(document.updated_at.as_json))
      assert document.stale_since?(document.updated_at - 1.second)
    end

    test "append_html appends to existing content and replaces empty content" do
      empty = docs_documents(:empty_document)
      assert_equal "<p>First</p>", empty.append_html("<p>First</p>")

      empty.content = "<p></p>"
      assert_equal "<p>First</p>", empty.append_html("<p>First</p>")

      notes = docs_documents(:meeting_notes)
      notes.content = "<h1>Notes</h1>"
      assert_equal "<h1>Notes</h1>\n<p>Added</p>", notes.append_html("<p>Added</p>")
    end

    test "replace_content replaces exact text once in text and markdown modes and rejects html mode" do
      document = docs_documents(:meeting_notes)
      document.content = "<h1>Notes</h1>\n<p>Status: draft &amp; pending</p>"

      default_result = document.replace_content(replace: "draft", with: "final")
      assert_includes default_result, "<p>Status: final &amp; pending</p>"

      markdown_result = document.replace_content(replace: "draft", with: "**done** and *shipped*", format: "markdown")
      assert_includes markdown_result, "<h1>Notes</h1>"
      assert_includes markdown_result, "<p>Status: <strong>done</strong> and <em>shipped</em> &amp; pending</p>"

      multiline_text = document.replace_content(replace: "draft", with: "line 1\nline 2", format: "text")
      assert_includes multiline_text, "<p>Status: line 1<br>line 2 &amp; pending</p>"

      backref_safe = document.replace_content(replace: "draft", with: '\1 \& done', format: "text")
      assert_includes backref_safe, '\1 \&amp; done'

      assert_raises(ArgumentError) do
        document.replace_content(replace: "draft", with: "final", format: "html")
      end
    end

    test "replace_content preserves attachments, tables, mentions, underline and highlight" do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("pdf bytes"), filename: "spec.pdf", content_type: "application/pdf")
      attachment_html = ActionText::Attachment.from_attachable(blob).to_html

      document = docs_documents(:meeting_notes)
      document.content = <<~HTML.strip
        <h1>Notes</h1>
        <p>Status: draft</p>
        <p>Hi <span class="mention" data-id="42">@Alice</span>, <u>underlined</u> and <mark>highlighted</mark></p>
        <table><thead><tr><th>Item</th><th>State</th></tr></thead><tbody><tr><td>API</td><td>pending</td></tr></tbody></table>
        <p>#{attachment_html}</p>
      HTML

      edited_markdown = document.replace_content(replace: "draft", with: "**final**", format: "markdown")
      assert_includes edited_markdown, "<p>Status: <strong>final</strong></p>"
      assert_includes edited_markdown, attachment_html
      assert_includes edited_markdown, %(<table><thead><tr><th>Item</th><th>State</th></tr></thead><tbody><tr><td>API</td><td>pending</td></tr></tbody></table>)
      assert_includes edited_markdown, %(<span class="mention" data-id="42">@Alice</span>)
      assert_includes edited_markdown, "<u>underlined</u>"
      assert_includes edited_markdown, "<mark>highlighted</mark>"

      document.content = edited_markdown
      edited_table_cell = document.replace_content(replace: "pending", with: "shipped", format: "text")
      assert_includes edited_table_cell, "<td>shipped</td>"
      assert_includes edited_table_cell, attachment_html
      assert_includes edited_table_cell, "<table>"
    ensure
      blob&.purge
    end

    test "replace_content refuses passages spanning formatting boundaries and block markdown" do
      document = docs_documents(:meeting_notes)
      document.content = "<h1>Notes</h1>\n<p>Status: <strong>draft</strong> &amp; pending</p>"

      plain_boundary = assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "Status: draft", with: "Status: final", format: "text")
      end
      assert_includes plain_boundary.message, "formatting boundaries"

      md_boundary = assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "Status: **draft**", with: "Status: **final**", format: "markdown")
      end
      assert_includes md_boundary.message, "formatting boundaries"

      block_md = assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "draft", with: "# Heading\n\n- Item", format: "markdown")
      end
      assert_includes block_md.message, "inline formatting"
    end

    test "replace_content matches rendered sanitized text, not raw sgids, tags, or hidden script text" do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("pdf bytes"), filename: "spec.pdf", content_type: "application/pdf")
      attachment_html = ActionText::Attachment.from_attachable(blob).to_html
      sgid = blob.attachable_sgid

      document = docs_documents(:meeting_notes)
      document.content = <<~HTML.strip
        <p>Status: <strong>draft</strong></p>
        <p>Status: draft</p>
        <p>#{attachment_html}</p>
        <p>Visible<script>hidden_secret</script></p>
      HTML

      # Cannot match attachment sgid or raw HTML markup
      assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: sgid, with: "x")
      end
      assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "<strong>draft</strong>", with: "final")
      end
      assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "hidden_secret", with: "x")
      end

      # Rendered text shows "Status: draft" twice (once formatted, once plain), so it is ambiguous
      ambiguous = assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "Status: draft", with: "Status: final")
      end
      assert_includes ambiguous.message, "2 times"
    ensure
      blob&.purge
    end

    test "replace_content raises on blank, missing, or multiple matches" do
      document = docs_documents(:meeting_notes)
      document.content = "<p>foo bar foo</p>"

      assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "", with: "x", format: "text")
      end
      assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "missing", with: "x", format: "text")
      end
      error = assert_raises(Docs::Document::ReplacementError) do
        document.replace_content(replace: "foo", with: "baz", format: "text")
      end
      assert_includes error.message, "2 times"
    end

    test "export_filename sanitizes filesystem characters, keeps unicode, and falls back when blank" do
      document = docs_documents(:meeting_notes)

      document.title = "Q4 Launch: Plan/Notes?"
      assert_equal "Q4 Launch Plan Notes.md", document.export_filename("md")

      document.title = "گزارش هفتگی"
      assert_equal "گزارش هفتگی.html", document.export_filename("html")

      document.title = "...///"
      assert_equal "document.md", document.export_filename("md")
    end

    test "to_markdown prepends title once and converts rich text" do
      document = docs_documents(:meeting_notes)
      document.title = "Meeting Notes"
      document.content = "<h2>Agenda</h2><p>Ship <strong>exports</strong></p>"

      assert_equal "# Meeting Notes\n\n## Agenda\n\nShip **exports**\n", document.to_markdown

      document.content = "<h1>Meeting Notes</h1><p>Already titled</p>"
      assert_equal "# Meeting Notes\n\nAlready titled\n", document.to_markdown

      empty = docs_documents(:empty_document)
      assert_equal "# Empty Document\n", empty.to_markdown
    end

    test "to_standalone_html returns a self-contained document linking attachments to app downloads" do
      pdf_blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("data"), filename: "budget.pdf", content_type: "application/pdf")
      image_blob = ActiveStorage::Blob.create_and_upload!(io: file_fixture("sample.png").open, filename: "diagram.png", content_type: "image/png")
      pdf_html = ActionText::Attachment.from_attachable(pdf_blob).to_html
      image_html = ActionText::Attachment.from_attachable(image_blob).to_html

      document = docs_documents(:meeting_notes)
      document.update!(
        title: "Review <Q4>",
        content: "<h2>Summary</h2><p>Looks <em>good</em></p>#{pdf_html}#{image_html}"
      )
      document.reload

      attachments = document.rich_text_content.embeds.attachments.index_by(&:blob_id)
      pdf_path = Rails.application.routes.url_helpers.tool_file_download_path(document.tool, attachments.fetch(pdf_blob.id))
      image_path = Rails.application.routes.url_helpers.tool_file_download_path(document.tool, attachments.fetch(image_blob.id))

      html = document.to_standalone_html
      assert_includes html, "<!DOCTYPE html>"
      assert_includes html, "<title>Review &lt;Q4&gt;</title>"
      assert_includes html, "<h1>Review &lt;Q4&gt;</h1>"
      assert_includes html, "<h2>Summary</h2>"
      assert_includes html, "<em>good</em>"
      assert_not_includes html, "action-text-attachment"
      assert_not_includes html, pdf_blob.attachable_sgid
      assert_not_includes html, image_blob.attachable_sgid

      parsed = Nokogiri::HTML5.parse(html)
      links = parsed.css("article a").to_h { |link| [ link.text, link["href"] ] }
      assert_equal({ "budget.pdf" => pdf_path, "diagram.png" => image_path }, links)

      custom_html = document.to_standalone_html { |att| "https://example.test/download/#{att.id}" }
      assert_includes custom_html, %(href="https://example.test/download/#{attachments.fetch(pdf_blob.id).id}")
      assert_includes custom_html, %(href="https://example.test/download/#{attachments.fetch(image_blob.id).id}")

      document.content = "<h1>Review &lt;Q4&gt;</h1><p>Body</p>"
      doc = Nokogiri::HTML5.parse(document.to_standalone_html)
      assert_equal 1, doc.css("h1").size
    ensure
      pdf_blob&.purge
      image_blob&.purge
    end

    test "to_standalone_html and to_markdown strip script tags and img onerror handlers" do
      document = docs_documents(:meeting_notes)
      document.title = "Safe Doc"
      document.content = %(<p>Safe text</p><script>alert(1)</script><img src="https://example.com/a.png" onerror="alert(1)" alt="pic"><img src="x" onerror="alert(2)">)

      html = document.to_standalone_html
      parsed = Nokogiri::HTML5.parse(html)
      assert_empty parsed.css("script")
      assert_empty parsed.css("[onerror]")
      assert_not_includes html, "<script"
      assert_not_includes html, "onerror"
      assert_not_includes html, "alert(1)"
      assert_not_includes html, "alert(2)"
      assert_includes html, "Safe text"

      markdown = document.to_markdown
      assert_not_includes markdown, "<script"
      assert_not_includes markdown, "onerror"
      assert_not_includes markdown, "alert(1)"
      assert_not_includes markdown, "alert(2)"
      assert_includes markdown, "Safe text"
    end

    test "global ActionText allowlist stays untouched while documents scrubber keeps tables and task lists safely" do
      %w[ table thead tbody tr th td label input ].each do |tag|
        assert_not_includes ActionText::ContentHelper.allowed_tags.to_a, tag
      end

      table_html = '<table><thead><tr><th colspan="2" rowspan="1">Header</th></tr></thead><tbody><tr><td><p>Cell A</p></td><td><p>Cell B</p></td></tr></tbody></table>'
      task_html = '<ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>Done</p></div></li><li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Todo</p></div></li></ul>'
      hostile_html = <<~HTML
        <table style="width:100%" onclick="alert(1)" colspan="2"><tbody><tr><td onerror="alert(2)" data-type="taskList">Safe</td></tr></tbody></table>
        <ul data-type="evil"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked" name="evil" value="1" form="f" formaction="https://evil.test" onclick="alert(5)"><span></span></label><div><p>Task</p></div></li></ul>
        <ul data-type="taskList"><li data-type="taskItem" data-checked="maybe"><label><input type="text" value="nope"></label><div><p>Bad attrs</p></div></li></ul>
        <p><input type="checkbox"><input type="text" value="nope"></p>
        <script>alert(3)</script>
        <img src="x" onerror="alert(4)">
      HTML

      document = docs_documents(:meeting_notes)
      document.update!(content: "#{table_html}#{task_html}")
      document.reload

      assert_equal "#{table_html}#{task_html}", document.sanitized_content_html

      read_only = Nokogiri::HTML5.fragment(document.sanitized_content_html(disable_checkboxes: true))
      read_checkboxes = read_only.css('input[type="checkbox"]')
      assert_equal 2, read_checkboxes.size
      assert read_checkboxes.all? { |cb| cb.key?("disabled") }

      rendered = Nokogiri::HTML5.fragment(document.rendered_content_html)
      assert_equal 1, rendered.css('.rich-text-content table th[colspan="2"][rowspan="1"]').size
      assert_equal 2, rendered.css('.rich-text-content ul[data-type="taskList"] > li[data-type="taskItem"] input[type="checkbox"][disabled]').size

      document.update!(content: hostile_html)
      document.reload

      sanitized = document.sanitized_content_html
      parsed = Nokogiri::HTML5.fragment(sanitized)
      assert_empty parsed.css("script")
      assert_empty parsed.css("[style], [onclick], [onerror], [name], [value], [form], [formaction]")
      assert_empty parsed.css('input[type="text"]')
      assert_empty parsed.css('p input[type="checkbox"]')
      assert_empty parsed.css('ul[data-type="evil"]')
      assert_empty parsed.css("td[data-type]")
      assert_empty parsed.css("table[colspan]")
      assert_empty parsed.css('li[data-checked="maybe"]')
      assert_equal 1, parsed.css('li[data-type="taskItem"] input[type="checkbox"]').size
      assert_equal 1, parsed.css("table td").size
      assert_includes sanitized, "Safe"
      assert_not_includes sanitized, "alert("
    end

    test "to_markdown and to_standalone_html preserve tables and task lists" do
      document = docs_documents(:meeting_notes)
      document.title = "Release Checklist"
      document.content = <<~HTML.strip
        <table><tbody><tr><th><p>Item</p></th><th><p>Owner</p></th></tr><tr><td><p>Docs</p></td><td><p>Alice</p></td></tr></tbody></table>
        <ul data-type="taskList">
          <li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>Write tests</p></div></li>
          <li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Ship release</p></div></li>
        </ul>
      HTML

      expected_md = <<~MD
        # Release Checklist

        | Item | Owner |
        | --- | --- |
        | Docs | Alice |

        - [x] Write tests
        - [ ] Ship release
      MD
      assert_equal expected_md, document.to_markdown

      standalone = document.to_standalone_html
      parsed = Nokogiri::HTML5.parse(standalone)
      assert_equal %w[Item Owner], parsed.css("article table th").map { |cell| cell.text.strip }
      assert_equal %w[Docs Alice], parsed.css("article table td").map { |cell| cell.text.strip }
      assert_equal 2, parsed.css('article ul[data-type="taskList"] > li[data-type="taskItem"]').size
      checkboxes = parsed.css('article input[type="checkbox"]')
      assert_equal 2, checkboxes.size
      assert checkboxes.all? { |cb| cb.key?("disabled") }
      assert checkboxes.first.key?("checked")
      assert_not checkboxes.last.key?("checked")
    end

    test "table text separates cells in plain text and search" do
      tool = tools(:my_docs)
      document = tool.documents.create!(
        title: "Staff",
        content: "<table><thead><tr><th>Name</th><th>Role</th></tr></thead><tbody><tr><td>Alice</td><td>Engineer</td></tr></tbody></table>"
      )

      assert_equal "Name Role\nAlice Engineer", document.content.to_plain_text
      assert_includes tool.documents.search("Alice Engineer"), document
    end
  end
end
