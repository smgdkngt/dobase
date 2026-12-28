# frozen_string_literal: true

# A picture of a few kilobytes can be thousands of pixels wide and high, and making a
# smaller copy of it takes the memory of all of them. Its size is read first, which costs
# nothing, and one larger than a camera makes gets no copy: it is only downloaded.
module LargePictures
  MAX_PIXELS = 50_000_000
  # An ordinary JPEG or PNG takes less of it: a phone's photo of 200 megapixels, a scan. But a
  # progressive one is there in one piece only, and one that has to be turned takes twice as much.
  MAX_STREAMED_PIXELS = 250_000_000
  MAX_TURNED_PIXELS = 120_000_000
  ONE_AT_A_TIME = Mutex.new

  def transform(file, format:)
    raise ActiveStorage::UnrepresentableError, "picture has more pixels than are copied" if LargePictures.too_large?(file.path)
    return super unless LargePictures.pixels(file.path) > MAX_PIXELS

    ONE_AT_A_TIME.synchronize { super }
  end

  def self.too_large?(path)
    picture = Vips::Image.new_from_file(path)
    most = if !streamed?(picture) then MAX_PIXELS
    elsif turned?(picture) then MAX_TURNED_PIXELS
    else MAX_STREAMED_PIXELS
    end
    picture.width * picture.height > most
  end

  def self.pixels(path)
    picture = Vips::Image.new_from_file(path)
    picture.width * picture.height
  end

  def self.turned?(picture)
    picture.get_typeof("orientation") != 0 && picture.get("orientation") > 1
  end

  def self.streamed?(picture)
    picture.get("vips-loader").start_with?("jpeg", "png") &&
      %w[interlaced jpeg-multiscan].none? { |field| picture.get_typeof(field) != 0 && picture.get(field) != 0 }
  end
end

# An answer, not a fault (ErrorReporting::ALREADY_HANDLED)
ActionDispatch::ExceptionWrapper.rescue_responses["ActiveStorage::UnrepresentableError"] = :unprocessable_entity

ActiveStorage::Transformers::Transformer.prepend(LargePictures)
