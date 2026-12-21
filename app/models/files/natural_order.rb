# frozen_string_literal: true

module Files
  # Names in the order a person reads them: "2 notes" before "10 notes", case
  # left aside. Used where a page lists what someone shared by its name.
  module NaturalOrder
    def self.sort(records)
      records.sort_by { |record| [ key(record.name), record.id ] }
    end

    def self.key(name)
      name.to_s.downcase.scan(/\d+|\D+/).map { |part| part.match?(/\A\d/) ? [ 0, part.to_i, part ] : [ 1, part ] }
    end
  end
end
