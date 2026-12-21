# frozen_string_literal: true

require "test_helper"

module Files
  class NaturalOrderTest < ActiveSupport::TestCase
    Named = Struct.new(:id, :name)

    test "numbers count as numbers and case is left aside" do
      names = [ "draaiboek.pdf", "10 slot.mp3", "03 lied.mp3", "Overig", "00 intro.mp3", "2 foto.jpg", "05 tekst.docx" ]
      records = names.each_with_index.map { |name, index| Named.new(index, name) }

      assert_equal [ "00 intro.mp3", "2 foto.jpg", "03 lied.mp3", "05 tekst.docx", "10 slot.mp3", "draaiboek.pdf", "Overig" ],
        NaturalOrder.sort(records).map(&:name)
    end
  end
end
