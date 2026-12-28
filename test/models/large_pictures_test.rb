# frozen_string_literal: true

require "test_helper"

class LargePicturesTest < ActiveSupport::TestCase
  def picture(width, height, extension)
    file = Tempfile.new([ "picture", extension ])
    Vips::Image.black(width, height).write_to_file(file.path)
    ActiveStorage::Blob.create_and_upload!(io: file, filename: "picture#{extension}")
  end

  test "a small file with a huge picture in it gets no smaller copy, and an ordinary one does" do
    assert_raises(ActiveStorage::UnrepresentableError) { picture(8000, 8000, ".webp").variant(resize_to_limit: [ 480, 480 ]).processed }

    small = picture(900, 600, ".png").variant(resize_to_limit: [ 480, 480 ]).processed
    assert_equal 480, Vips::Image.new_from_buffer(small.download, "").width
  end

  test "a phone's largest photo and a scan get one, and as large a picture that is read in one piece doesn't" do
    [ ".jpg", ".png" ].each do |extension|
      assert_not LargePictures.too_large?(photo(extension)), extension
      assert LargePictures.too_large?(photo(extension, interlace: true)), "progressive #{extension}"
    end
  end

  test "a large photo that has to be turned gets one up to a size" do
    file = Tempfile.new([ "upright", ".jpg" ])
    Vips::Image.black(16_000, 8000).mutate { |picture| picture.set_type!(GObject::GINT_TYPE, "orientation", 6) }.write_to_file(file.path)

    assert LargePictures.too_large?(file.path)
    assert_not LargePictures.too_large?(photo(".jpg"))
  end

  test "a picture over the ordinary size is copied too" do
    blob = ActiveStorage::Blob.create_and_upload!(io: File.open(photo(".png")), filename: "scan.png")

    assert_equal 480, Vips::Image.new_from_buffer(blob.variant(resize_to_limit: [ 480, 480 ]).processed.download, "").width
  end

  private
    # A file of its own each time: libvips remembers what it read by its name
    def photo(extension, **options)
      @files = [ *@files, Tempfile.new([ "photo", extension ]) ]
      Vips::Image.black(12_000, 9000).write_to_file(@files.last.path, **options)
      @files.last.path
    end
end
