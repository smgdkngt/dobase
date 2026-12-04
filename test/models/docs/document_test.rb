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
  end
end
