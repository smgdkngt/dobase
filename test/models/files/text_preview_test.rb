# frozen_string_literal: true

require "test_helper"

module Files
  class TextPreviewTest < ActiveSupport::TestCase
    setup { @tool = tools(:my_files) }

    def upload(name, content, content_type: "text/plain")
      @tool.file_items.create!(name: name, file: { io: StringIO.new(content), filename: name, content_type: content_type })
    end

    test "text files are shown as text" do
      item = upload("notes.txt", "Hello there")

      assert item.text?
      assert_not item.markdown?
      assert_equal "Hello there", item.preview_text
    end

    test "a markdown file is markdown, whatever its content type says" do
      item = upload("README.md", "# Title", content_type: "application/octet-stream")

      assert item.text?
      assert item.markdown?
    end

    test "code files are shown as text, whatever their content type says" do
      %w[app.ts App.tsx index.mjs main.go query.graphql].each do |name|
        assert upload(name, "const x = 1\n", content_type: "application/octet-stream").text?, "#{name} should preview as text"
      end
    end

    test "a video with a code file's extension is still a video" do
      item = upload("clip.ts", "G@\x00\x10", content_type: "video/mp2t")
      item.file.blob.update!(content_type: "video/mp2t")

      assert_not item.reload.text?
    end

    test "an image is not text" do
      item = upload("photo.png", "\x89PNG\r\n", content_type: "image/png")

      assert_not item.text?
    end

    test "a file larger than the limit shows its first part and trims split UTF-8 characters" do
      chunk = "é" * (FilePreview::MAX_TEXT_BYTES / 2)
      content = "a#{chunk}tail"
      item = upload("big.log", content)

      assert item.preview_too_large?
      preview = item.preview_text
      assert_not_nil preview
      assert preview.valid_encoding?
      assert_operator preview.bytesize, :<=, FilePreview::MAX_TEXT_BYTES
      assert preview.start_with?("aéé")
      assert_not preview.end_with?("tail")
    end

    test "a file that only claims to be text has nothing to show" do
      item = upload("broken.txt", "\xff\xfe\x00binary")

      assert item.text?
      assert_nil item.preview_text
    end
  end
end
