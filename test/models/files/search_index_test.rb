# frozen_string_literal: true

require "test_helper"

module Files
  class SearchIndexTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper
    include OfficeFilesHelper
    include QueryCountTestHelper

    setup do
      @tool = tools(:my_files)
      @folder = file_folders(:documents)
    end

    def upload(name, content, folder: nil, content_type: "text/plain")
      @tool.file_items.create!(
        name: name,
        folder: folder,
        file: { io: StringIO.new(content), filename: name, content_type: content_type }
      )
    end

    test "creating a file indexes metadata immediately and enqueues body indexing after commit" do
      item = nil
      assert_enqueued_with(job: Files::IndexSearchJob) do
        item = upload("client-call.md", "We discussed the zephyr milestone.", folder: @folder, content_type: "text/markdown")
      end

      assert_includes @tool.file_items.active.search("client call").to_a, item
      assert_includes @tool.file_items.active.search("Documents").to_a, item
      assert_empty @tool.file_items.active.search("zephyr").to_a

      perform_enqueued_jobs

      found = @tool.file_items.active.search("zephyr")
        .select("file_items.*, file_hits.hit_folder_path, file_hits.hit_snippet")
        .sole
      assert_equal item.id, found.id
      assert_equal "Documents", found.hit_folder_path
      assert_includes Files::SearchIndex.excerpt_from(found.hit_snippet), "zephyr milestone"
    end

    test "indexes text, markdown, csv, and docx files via FilePreview" do
      perform_enqueued_jobs do
        @txt = upload("notes.txt", "Plain text flamingo note")
        @md = upload("transcript.md", "# Standup\n\nDiscussed **albatross** rollout", content_type: "text/markdown")
        @csv = upload("prices.csv", "Item,Code\nWidget,NARWHAL-42\n", content_type: "text/csv")
        @docx = upload("brief.docx", file_fixture("sample.docx").binread,
          content_type: "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
      end

      assert_equal [ @txt ], @tool.file_items.active.search("flamingo").to_a
      assert_equal [ @md ], @tool.file_items.active.search("albatross").to_a
      assert_equal [ @csv ], @tool.file_items.active.search("narwhal").to_a
      assert_equal [ @docx ], @tool.file_items.active.search("Quarterly report").to_a
    end

    test "does not enqueue body indexing for non-text binary files" do
      assert_no_enqueued_jobs(only: Files::IndexSearchJob) do
        upload("sample.png", file_fixture("sample.png").binread, content_type: "image/png")
      end
    end

    test "renaming or moving a file updates the index while preserving body text" do
      item = nil
      perform_enqueued_jobs do
        item = upload("draft.md", "Confidential pelican strategy", folder: @folder, content_type: "text/markdown")
      end

      item.update!(name: "final-plan.md")
      assert_includes @tool.file_items.active.search("final plan").to_a, item
      assert_includes @tool.file_items.active.search("pelican").to_a, item

      photos = file_folders(:photos)
      item.update!(folder: photos)
      assert_includes @tool.file_items.active.search("Photos pelican").to_a, item
      assert_empty @tool.file_items.active.search("Documents pelican").to_a
    end

    test "renaming or moving a folder updates folder paths of nested files" do
      subfolder = file_folders(:nested_folder)
      item = nil
      perform_enqueued_jobs do
        item = upload("overleg.md", "Agenda item toucan", folder: subfolder, content_type: "text/markdown")
      end

      @folder.update!(name: "Acme Client")

      found = @tool.file_items.active.search("Acme toucan")
        .select("file_items.*, file_hits.hit_folder_path")
        .sole
      assert_equal item.id, found.id
      assert_equal "Acme Client/Subfolder", found.hit_folder_path
      assert_empty @tool.file_items.active.search("Documents toucan").to_a
    end

    test "renaming or moving a folder with many files updates the index in constant queries" do
      destination = @tool.file_folders.create!(name: "Archive")
      other_destination = @tool.file_folders.create!(name: "Vault")
      target = @tool.file_folders.create!(name: "Clients", parent: destination)
      sub = @tool.file_folders.create!(name: "Projects", parent: target)

      perform_enqueued_jobs do
        2.times { |i| upload("small-#{i}.txt", "kestrel item #{i}", folder: sub) }
      end
      few_rename_queries = count_queries { target.update!(name: "Customers") }
      few_move_queries = count_queries { target.update!(parent: other_destination) }

      perform_enqueued_jobs do
        30.times { |i| upload("many-#{i}.txt", "falcon item #{i}", folder: i.even? ? target : sub) }
      end
      many_rename_queries = count_queries { target.update!(name: "Accounts") }
      many_move_queries = count_queries { target.update!(parent: destination) }

      assert_equal few_rename_queries, many_rename_queries
      assert_equal few_move_queries, many_move_queries

      found = @tool.file_items.active.search("Archive Accounts falcon").to_a
      assert_equal 30, found.size
      assert_empty @tool.file_items.active.search("Vault falcon").to_a
      assert_empty @tool.file_items.active.search("Customers falcon").to_a
    end

    test "renaming a searchable file to a non-searchable type clears its indexed body" do
      item = nil
      perform_enqueued_jobs do
        item = @tool.file_items.create!(
          name: "secret.txt",
          file: { io: StringIO.new("Unique quokka phrase"), filename: "secret.txt", content_type: "application/octet-stream", identify: false }
        )
      end
      assert_equal [ item ], @tool.file_items.active.search("quokka").to_a

      assert_no_enqueued_jobs(only: Files::IndexSearchJob) do
        item.update!(name: "secret.bin")
      end
      assert_empty @tool.file_items.active.search("quokka").to_a
      assert_equal [ item ], @tool.file_items.active.search("secret.bin").to_a

      perform_enqueued_jobs do
        item.update!(name: "secret.txt")
      end
      assert_equal [ item ], @tool.file_items.active.search("quokka").to_a
    end

    test "excerpt_from strips control, invisible, and Unicode tag characters" do
      raw = "Before \u0001quokka\u0002\e[31m\u0007\u202E\u200B\u{E0049}\u{E0067}\u{E006E}\u{E006F}\u{E0072}\u{E0065} after"
      assert_equal "Before quokka [31m after", SearchIndex.excerpt_from(raw)

      perform_enqueued_jobs do
        upload("tricky.txt", "Note about ibex\u202E\u200B\u{E0041}\u{E0042}\u0007\nnext line")
      end
      hit = @tool.file_items.active.search("ibex")
        .select("file_items.*, file_hits.hit_snippet")
        .sole
      excerpt = SearchIndex.excerpt_from(hit.hit_snippet)
      assert_equal "Note about ibex next line", excerpt
    end

    test "removing a file removes it from the index and trashing hides it until restored" do
      item = nil
      perform_enqueued_jobs do
        item = upload("archive.txt", "Unique puffin keyword")
      end

      item.trash!
      assert_empty @tool.file_items.active.search("puffin").to_a

      item.restore!
      assert_equal [ item ], @tool.file_items.active.search("puffin").to_a

      item.destroy!
      assert_empty @tool.file_items.search("puffin").to_a
    end

    test "handles quoted phrases, diacritics, and special FTS5 characters safely" do
      perform_enqueued_jobs do
        @cafe = upload("café-notes.txt", "Meeting at the café about exact phrase matching")
      end

      assert_equal [ @cafe ], @tool.file_items.active.search("cafe").to_a
      assert_equal [ @cafe ], @tool.file_items.active.search('"exact phrase"').to_a
      assert_empty @tool.file_items.active.search('"phrase exact"').to_a
      assert_nil SearchIndex.query(%( "" *** ))
      assert_nothing_raised { @tool.file_items.active.search(%(NEAR( "x" ) AND -y ^z)).to_a }
    end

    test "ranks name matches above folder path and body matches" do
      perform_enqueued_jobs do
        @body_hit = upload("transcript.txt", "We talked about walrus logistics")
        @name_hit = upload("walrus.txt", "Short note")
      end

      ranked = @tool.file_items.active.search("walrus").order(Arel.sql("file_hits.hit_score")).to_a
      assert_equal [ @name_hit, @body_hit ], ranked
    end

    test "excerpt_from returns nil when only the file name matched" do
      perform_enqueued_jobs do
        upload("quarterly-zebra.txt", "Nothing matching in the text itself")
      end

      hit = @tool.file_items.active.search("zebra")
        .select("file_items.*, file_hits.hit_snippet")
        .sole
      assert_nil SearchIndex.excerpt_from(hit.hit_snippet)
    end

    test "unique_name_in numbers duplicates cleanly" do
      assert_equal "readme (2).txt", Item.unique_name_in(@tool, nil, "readme.txt")
      assert_equal "readme (3).txt", Item.unique_name_in(@tool, nil, "readme.txt", taken: [ "readme (2).txt" ])
      assert_equal "fresh.txt", Item.unique_name_in(@tool, nil, "fresh.txt")
    end

    test "sorted scope orders by name, size, and date" do
      small = @tool.file_items.create!(name: "alpha.txt", file_size: 10, created_at: 3.days.ago)
      large = @tool.file_items.create!(name: "zeta.txt", file_size: 5000, created_at: 1.day.ago)
      ids = [ small.id, large.id ]

      assert_equal [ small.id, large.id ], @tool.file_items.where(id: ids).sorted("name", "asc").pluck(:id)
      assert_equal [ large.id, small.id ], @tool.file_items.where(id: ids).sorted("name", "desc").pluck(:id)
      assert_equal [ large.id, small.id ], @tool.file_items.where(id: ids).sorted("size", "desc").pluck(:id)
      assert_equal [ small.id, large.id ], @tool.file_items.where(id: ids).sorted("size", "asc").pluck(:id)
      assert_equal [ large.id, small.id ], @tool.file_items.where(id: ids).sorted("date", "desc").pluck(:id)
      assert_equal [ small.id, large.id ], @tool.file_items.where(id: ids).sorted("date", "asc").pluck(:id)
    end
  end
end
