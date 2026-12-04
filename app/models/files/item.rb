# frozen_string_literal: true

module Files
  class Item < ApplicationRecord
    include HumanFileSize
    include Trackable
    include BlockedFileType

    self.table_name = "file_items"

    MAX_FILE_SIZE = 200.megabytes
    SORT_FIELDS = %w[name size date].freeze
    SORT_DIRECTIONS = %w[asc desc].freeze
    DEFAULT_SORT_DIRECTIONS = { "name" => "asc", "size" => "desc", "date" => "desc" }.freeze

    belongs_to :tool
    belongs_to :folder, class_name: "Files::Folder", optional: true
    has_one :share, as: :shareable, class_name: "Files::Share", dependent: :destroy
    # A folder full of photos used to load every original in full. Thumbnails are made when
    # a file is uploaded, and a smaller copy is used to show a picture on screen.
    has_one_attached :file do |attachable|
      attachable.variant :thumb, resize_to_limit: [ 480, 480 ], preprocessed: true
      attachable.variant :preview, resize_to_limit: [ 1600, 1600 ]
    end

    validates :name, presence: true
    validate :file_size_limit, if: -> { file.attached? }
    # Downloads and share links serve the file under its name, not the one it
    # was uploaded with, so a rename is held to the blocked types as well
    validate :name_type_allowed, if: :will_save_change_to_name?

    scope :active, -> { where(trashed_at: nil) }
    scope :trashed, -> { where.not(trashed_at: nil) }
    scope :trashed_roots, -> {
      trashed.where("file_items.folder_id IS NULL OR NOT EXISTS (SELECT 1 FROM file_folders f WHERE f.id = file_items.folder_id AND f.trashed_at IS NOT NULL)")
    }
    scope :recently_trashed, -> { trashed.order(trashed_at: :desc, id: :desc) }
    scope :roots, -> { where(folder_id: nil) }
    scope :ordered, -> { order(:position, :name) }
    scope :search, ->(query) {
      fts = SearchIndex.query(query)
      fts ? joins(sanitize_sql_array([ "JOIN #{SearchIndex::HITS} ON file_hits.hit_id = file_items.id", fts ])) : none
    }
    scope :sorted, ->(field = nil, dir = nil) {
      field = field.to_s.presence_in(SORT_FIELDS) || "name"
      direction = dir.to_s.presence_in(SORT_DIRECTIONS) || DEFAULT_SORT_DIRECTIONS.fetch(field)
      sql_dir = direction == "desc" ? "DESC" : "ASC"

      case field
      when "size"
        order(Arel.sql("COALESCE(file_items.file_size, 0) #{sql_dir}"), Arel.sql("LOWER(file_items.name) ASC"), id: :asc)
      when "date"
        order(created_at: direction.to_sym, id: direction.to_sym)
      else
        order(Arel.sql("LOWER(file_items.name) #{sql_dir}"), id: direction.to_sym)
      end
    }

    def self.unique_name_in(tool, folder_id, name, taken: [])
      existing = tool.file_items.active.where(folder_id: folder_id).pluck(:name).to_set
      existing.merge(taken)
      return name unless existing.include?(name)

      ext = File.extname(name)
      stem = ext.empty? ? name : name[0...-ext.length]
      number = 2
      loop do
        candidate = "#{stem} (#{number})#{ext}"
        return candidate unless existing.include?(candidate)

        number += 1
      end
    end

    def trashed? = trashed_at.present?

    def trash!(at: Time.current)
      return if trashed?

      update!(trashed_at: at)
    end

    def restore!
      return unless trashed?

      update!(trashed_at: nil, folder_id: (folder&.trashed? ? nil : folder_id))
    end

    before_save :cache_file_metadata, if: -> { file.attached? }
    before_save :track_file_replacement
    # A file added is heard outside the browser (Event): its name, where it is and how big
    after_create_commit -> { ::Event.record("file.created", tool: tool, record: self, name: name, folder: folder_path, size: file_size) }
    after_create_commit :sync_search_index_on_create
    after_update_commit :sync_search_index_on_update
    after_destroy_commit -> { SearchIndex.remove(id) }

    def extension
      File.extname(name).delete(".").downcase
    end

    def image?
      content_type&.start_with?("image/")
    end

    # SVGs and anything else vips can't read stay as they are
    def thumbnail
      file.variable? ? file.variant(:thumb) : file
    end

    def display_copy
      file.variable? ? file.variant(:preview) : file
    end

    def video?
      content_type&.start_with?("video/")
    end

    def audio?
      content_type&.start_with?("audio/")
    end

    # What a page shows of the file without downloading it: FilePreview reads it, for
    # this file as for an attachment anywhere else
    def preview
      return unless file.attached?

      @preview = FilePreview.new(file.blob, name: name) unless @preview&.blob == file.blob && @preview.name == name
      @preview
    end

    delegate :text?, :markdown?, :preview_too_large?, :preview_text,
      :table?, :sheets, :document?, :document, :read?, to: :preview, allow_nil: true

    def pdf?
      content_type == "application/pdf"
    end

    def previewable?
      image? || video? || audio? || pdf?
    end

    def icon_name
      FilePreview.icon_name(content_type: content_type, extension: extension)
    end

    # The folders it is in, from the top: "Clients/Acme". Nil at the top itself.
    def folder_path
      folder&.breadcrumbs&.map(&:name)&.join("/")
    end

    private

    def cache_file_metadata
      self.file_size = file.blob.byte_size
      self.content_type = file.blob.content_type
    end

    def track_file_replacement
      @reindex_body = true if attachment_changes.key?("file")
    end

    def sync_search_index_on_create
      @reindex_body = false
      SearchIndex.write_metadata(self)
      IndexSearchJob.perform_later(id) if file.attached? && preview&.searchable?
    end

    def sync_search_index_on_update
      replaced = @reindex_body
      @reindex_body = false
      return unless saved_change_to_name? || saved_change_to_folder_id? || replaced

      searchable = file.attached? && preview&.searchable?
      if (saved_change_to_name? || replaced) && !searchable
        SearchIndex.write_metadata(self, body: "")
      else
        SearchIndex.write_metadata(self)
        IndexSearchJob.perform_later(id) if (replaced || saved_change_to_name?) && searchable
      end
    end

    # The same words as for a refused upload, and said once when both the
    # upload and the name it gets are a program
    def name_type_allowed
      return unless (extension = BlockedFileType.blocked_extension(name))

      message = "type .#{extension} is not allowed for security reasons"
      errors.add(:file, message) unless errors.added?(:file, message)
    end

    def file_size_limit
      if file.blob.byte_size > MAX_FILE_SIZE
        errors.add(:file, _("is too large. Maximum size is %{size}MB", size: MAX_FILE_SIZE / 1.megabyte))
      end
    end
  end
end
