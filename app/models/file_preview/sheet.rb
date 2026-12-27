# frozen_string_literal: true

class FilePreview
  # One sheet of a table as a page shows it: its cells as text, no more than MAX_ROWS by
  # MAX_COLUMNS of them, every row as wide as the widest, and whether the file had more.
  # `room` is how much of the file may still be shown (MAX_TABLES_LENGTH).
  # `cut` says that it stopped for that.
  Sheet = Data.define(:name, :rows, :more, :cut) do
    # From rows of anything. One row more than MAX_ROWS says there are more, as does `more`.
    def self.from(name, rows, more: false, room: MAX_TABLES_LENGTH)
      more ||= rows.size > MAX_ROWS || rows.any? { |row| row.size > MAX_COLUMNS }
      width = [ rows.first(MAX_ROWS).map(&:size).max.to_i, MAX_COLUMNS ].min
      cells = []
      cut = false
      rows.first(MAX_ROWS).each do |row|
        shown = Array.new(width) { |column| row[column].to_s.truncate(MAX_CELL_LENGTH) }
        room -= length_of(shown)
        break more = cut = true if room.negative?

        cells << shown
      end

      new(name: name, rows: cells, more: more, cut: cut)
    end

    # A row counts as well: an empty one is drawn too
    def self.length_of(row)
      CELL_LENGTH + row.sum { |cell| CELL_LENGTH + ERB::Util.html_escape(cell).bytesize }
    end

    def length
      rows.sum { |row| self.class.length_of(row) }
    end
  end
end
