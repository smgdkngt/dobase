# frozen_string_literal: true

module Tools
  module Files
    class UploadsController < ApplicationController
      include ToolScoped
      include TakesDropped

      ON_CONFLICT_OPTIONS = %w[ask replace keep skip].freeze

      restrict_in_demo only: :create

      allow_access_tokens

      # Takes files[] (or a single file) and an optional folder_id. Either every
      # file is saved or, when one of them is refused, none are. Or `dropped`: the
      # files of what was dragged here (a file elsewhere, a mail's attachments).
      def create
        folder = params[:folder_id].present? ? @tool.file_folders.active.find(params[:folder_id]) : nil
        raw_conflict = params[:on_conflict].presence
        if raw_conflict && !raw_conflict.in?(ON_CONFLICT_OPTIONS)
          return render_errors(folder, [ "on_conflict must be ask, replace, keep, or skip" ])
        end

        on_conflict = raw_conflict || ("keep" if dropped)
        uploaded_files = incoming_files
        if uploaded_files.empty?
          return render_errors(folder, [ dropped ? "#{dropped.title} has no files" : "No file was uploaded" ])
        end

        existing_by_name = existing_files_by_name(folder)
        @files, to_trash = build_files(folder, uploaded_files, existing_by_name, on_conflict)
        errors = validation_errors(@files)
        return render_errors(folder, errors) if errors.any?

        if on_conflict == "ask"
          conflicts = uploaded_files.filter_map { |file| existing_by_name[filename_for(file)] }.uniq(&:id)
          return render_conflict(folder, conflicts) if conflicts.any?
        end

        if @files.empty?
          announce_no_change
          return respond_to do |format|
            format.html { redirect_to tool_files_path(@tool, folder_id: folder&.id) }
            format.json { render :create, status: :ok }
          end
        end

        ApplicationRecord.transaction do
          to_trash.each(&:trash!)
          @files.each(&:save!)
        end
        notify_uploads

        respond_to do |format|
          format.html { redirect_to tool_files_path(@tool, folder_id: folder&.id) }
          format.json { render :create, status: :created }
        end
      end

      private

      def incoming_files
        if dropped
          dropped.blobs
        else
          Array(params[:files].presence || params[:file]).select { |uploaded_file| uploaded_file.respond_to?(:original_filename) }
        end
      end

      def filename_for(uploaded_file)
        uploaded_file.respond_to?(:original_filename) ? uploaded_file.original_filename : uploaded_file.filename.to_s
      end

      def existing_files_by_name(folder)
        (folder&.files&.active || @tool.file_items.active.roots)
          .order(updated_at: :desc, id: :desc)
          .each_with_object({}) { |item, map| map[item.name] ||= item }
      end

      def build_files(folder, uploaded_files, existing_by_name, on_conflict)
        base_position = (folder&.files&.active || @tool.file_items.active.roots).maximum(:position).to_i
        taken = []
        built = []
        to_trash = []

        uploaded_files.each_with_index do |uploaded_file, index|
          name = filename_for(uploaded_file)

          case on_conflict
          when "skip"
            next if existing_by_name.key?(name) || taken.include?(name)

            taken << name
            built << build_new_item(folder, name, uploaded_file, base_position + index + 1)
          when "replace"
            if (existing = existing_by_name[name]) && !to_trash.include?(existing)
              to_trash << existing
            end
            built.reject! { |entry| entry.name == name }
            built << build_new_item(folder, name, uploaded_file, base_position + index + 1)
          when "keep"
            unique_name = ::Files::Item.unique_name_in(@tool, folder&.id, name, taken: taken)
            taken << unique_name
            built << build_new_item(folder, unique_name, uploaded_file, base_position + index + 1)
          else
            built << build_new_item(folder, name, uploaded_file, base_position + index + 1)
          end
        end

        [ built, to_trash ]
      end

      def build_new_item(folder, name, uploaded_file, position)
        file_item = @tool.file_items.new(
          name: name,
          folder: folder,
          position: position,
          created_by: current_user,
          updated_by: current_user
        )
        file_item.file.attach(uploaded_file)
        file_item
      end

      # Each message names its file, so a refused file is easy to find among many.
      def validation_errors(files)
        files.reject(&:valid?).flat_map do |file_item|
          file_item.errors.full_messages.map { |message| "#{file_item.name}: #{message}" }
        end
      end

      def render_errors(folder, errors)
        respond_to do |format|
          format.html { redirect_to tool_files_path(@tool, folder_id: folder&.id), alert: errors.join(", ") }
          format.json { render json: { errors: errors }, status: :unprocessable_entity }
        end
      end

      def render_conflict(folder, conflicts)
        message = conflict_message(conflicts)
        respond_to do |format|
          format.html { redirect_to tool_files_path(@tool, folder_id: folder&.id), alert: message }
          format.json do
            render json: {
              error: message,
              conflicts: conflicts.map { |item| { id: item.id, name: item.name, file_size: item.file_size, updated_at: item.updated_at } }
            }, status: :conflict
          end
        end
      end

      def conflict_message(conflicts)
        if conflicts.one?
          _("%{name} already exists in this folder.", name: conflicts.first.name)
        else
          n_("%{count} file already exists in this folder: %{names}.",
             "%{count} files already exist in this folder: %{names}.",
             conflicts.size,
             names: conflicts.map(&:name).join(", "))
        end
      end

      def notify_uploads
        recipients = @tool.notifiable_users.where.not(id: current_user.id)
        return if recipients.none?

        FileUploadedNotifier.with(file: @files.last, uploader: current_user, tool: @tool).deliver(recipients)
        recipients.each(&:prune_notifications!)
      end
    end
  end
end
