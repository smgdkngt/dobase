# frozen_string_literal: true

module Tools
  class FilesController < ApplicationController
    include ToolScoped

    allow_access_tokens
    before_action :set_folder, only: :show

    def show
      @query = params[:q].to_s.squish.presence
      @sort, @dir = resolve_sort

      if @query
        @folders = search_folders
        @files = search_files
      else
        @folders = current_folders.sorted(@sort, @dir).includes(:share, :created_by)
        # Thumbnails need the attachment, the blob and the variant record of each file
        @files = current_files.sorted(@sort, @dir).includes(:share, :created_by, file_attachment: { blob: :variant_records })
      end

      ::Files::FolderVisit.record(current_user, @folder) if @folder && request.format.html? && !access_token_request?
      @new_files = ::Files::FolderVisit.with_new_files(current_user, @folders)

      respond_to do |format|
        format.html do
          @trash_count = @tool.file_folders.trashed_roots.count + @tool.file_items.trashed_roots.count
          @ancestors = @folder&.breadcrumbs || []
          @folder_tree = ::Files::Folder.tree_for(@tool)
          @view_mode = params[:view].presence_in(%w[grid list]) || cookies[:files_view] || "list"
          # The gallery's large view / slideshow steps through these, in the same order as the grid
          @images = @files.select(&:image?)
          @folder_file_counts = @tool.file_items.active.where(folder_id: @folders.map(&:id)).group(:folder_id).count

          # Save preference to cookie if changed via URL param
          if params[:view].present? && params[:view] != cookies[:files_view]
            cookies[:files_view] = { value: params[:view], expires: 1.year.from_now }
          end
          if params[:sort].present? && params[:sort].in?(::Files::Item::SORT_FIELDS)
            cookies[:files_sort] = { value: @sort, expires: 1.year.from_now }
            cookies[:files_dir] = { value: @dir, expires: 1.year.from_now }
          end
        end
        format.json
      end
    end

    private

    def set_folder
      @folder = @tool.file_folders.active.find(params[:folder_id]) if params[:folder_id].present?
    end

    def resolve_sort
      raw_sort = params[:sort].presence || (cookies[:files_sort] if request.format.html?)
      sort = raw_sort.presence_in(::Files::Item::SORT_FIELDS) || "name"
      raw_dir = params[:dir].presence || (cookies[:files_dir] if request.format.html? && params[:sort].blank?)
      dir = raw_dir.presence_in(::Files::Item::SORT_DIRECTIONS) || ::Files::Item::DEFAULT_SORT_DIRECTIONS.fetch(sort)
      [ sort, dir ]
    end

    def current_folders
      @folder ? @folder.children.active : @tool.file_folders.active.roots
    end

    def current_files
      @folder ? @folder.files.active : @tool.file_items.active.roots
    end

    def search_folders
      scope = @folder ? @tool.file_folders.active.where(id: @folder.descendant_ids) : @tool.file_folders.active
      words = @query.scan(/"([^"]+)"|(\S+)/).map { |phrase, word| (phrase || word).squish }.reject(&:empty?).first(8)
      return scope.none if words.empty?

      binds = {}
      conditions = words.each_with_index.map do |typed, index|
        forms = [ typed.downcase, typed ].uniq
        likes = forms.each_with_index.map do |form, variant|
          binds[:"w#{index}_#{variant}"] = "%#{ActiveRecord::Base.sanitize_sql_like(form)}%"
          "file_folders.name LIKE :w#{index}_#{variant} ESCAPE '\\'"
        end
        "(#{likes.join(" OR ")})"
      end

      scope.where(conditions.join(" AND "), binds).sorted(@sort, @dir).includes(:share, :created_by)
    end

    def search_files
      scope = @tool.file_items.active.search(@query)
      scope = scope.where(folder_id: [ @folder.id ] + @folder.descendant_ids) if @folder
      scope = scope.select("file_items.*, file_hits.hit_score, file_hits.hit_folder_path, file_hits.hit_snippet")
      scope = params[:sort].present? ? scope.sorted(@sort, @dir) : scope.order(Arel.sql("file_hits.hit_score"), updated_at: :desc)
      scope.includes(:share, :created_by, file_attachment: { blob: :variant_records })
    end
  end
end
