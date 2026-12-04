# frozen_string_literal: true

module Tools
  module Mails
    class BulkActionsController < ApplicationController
      include ToolScoped
      include NextMailNavigation

      allow_access_tokens

      # Each selected message can queue an IMAP job. Select-all in the mail list only covers the current page.
      MAX_MESSAGES = 200
      ACTIONS = %w[trash restore archive unarchive junk not_junk mark_read mark_unread star unstar move_to_folder delete].freeze
      SELECT_ALL_UNDO_KINDS = {
        "archive" => "unarchive",
        "trash" => "put_back",
        "junk" => "put_back",
        "not_junk" => "put_back",
        "move_to_folder" => "put_back"
      }.freeze
      # More than this can't fit Mails::Undo::LONGEST (1,800 bytes) in the flash cookie
      MAX_UNDO_IDS = 500

      # POST /tools/:tool_id/mails/bulk
      def create
        @mail_account = @tool.mail_account
        unless @mail_account
          respond_to do |format|
            format.html { redirect_to new_tool_mails_account_path(@tool), alert: _("Please configure your mail account first.") }
            format.json { render json: { error: "Mail account not configured" }, status: :not_found }
          end
          return
        end

        action = params[:action_type]

        if action == "delete" && access_token_request?
          render json: { error: "This action isn't available to access tokens" }, status: :forbidden
          return
        end

        if action == "trash" && access_token_request? && !@mail_account.server_trash?
          render json: { error: "This account's mail server has no trash folder, so trashing would delete the mail there. Archive it instead." },
            status: :unprocessable_entity
          return
        end

        if action == "junk" && !@mail_account.junk_folder?
          respond_to do |format|
            format.html { redirect_back fallback_location: tool_mails_path(@tool), alert: _("This account's mail server has no junk folder.") }
            format.json { render json: { error: "This account's mail server has no junk folder." }, status: :unprocessable_entity }
          end
          return
        end

        if ActiveModel::Type::Boolean.new.cast(params[:select_all])
          enqueue_select_all(action)
          return
        end

        message_ids = Array.wrap(params[:message_ids])

        if message_ids.size > MAX_MESSAGES
          respond_to do |format|
            format.html { redirect_back fallback_location: tool_mails_path(@tool), alert: _("Select up to %{count} emails at a time.", count: MAX_MESSAGES) }
            format.json { render json: { error: "Select up to #{MAX_MESSAGES} emails at a time." }, status: :unprocessable_entity }
          end
          return
        end

        messages = @mail_account.messages.where(id: message_ids)
        if request.format.json?
          found_ids = messages.pluck(:id).to_set
          missing_ids = message_ids.reject { |id| id.to_s.match?(/\A\d+\z/) && found_ids.include?(id.to_i) }.uniq(&:to_s)
          if missing_ids.any?
            error = missing_ids.one? ? "Message not found: #{missing_ids.first}" : "Messages not found: #{missing_ids.join(', ')}"
            render json: { error: error }, status: :not_found
            return
          end
        end

        folder = params[:folder].presence || "inbox"
        count = 0
        result_folder = nil

        notice = case action
        when "trash"
          count = undoable(:put_back, conversations_of(messages, folder)) { @mail_account.trash(_1) }.size
          n_("%{count} email moved to trash.", "%{count} emails moved to trash.", count)
        when "restore"
          count = @mail_account.restore(conversations_of(messages, "trash").to_a).size
          n_("%{count} email restored.", "%{count} emails restored.", count)
        when "archive"
          count = undoable(:unarchive, conversations_of(messages, folder)) { @mail_account.archive(_1) }.size
          n_("%{count} email archived.", "%{count} emails archived.", count)
        when "unarchive"
          count = @mail_account.unarchive(conversations_of(messages, "archive").to_a).size
          n_("%{count} email unarchived.", "%{count} emails unarchived.", count)
        when "junk"
          count = undoable(:put_back, conversations_of(messages, folder).not_draft) { @mail_account.mark_as_junk(_1) }.size
          n_("%{count} email moved to Junk.", "%{count} emails moved to Junk.", count)
        when "not_junk"
          count = undoable(:put_back, conversations_of(messages, "junk")) { @mail_account.not_junk(_1) }.size
          n_("%{count} email moved to the inbox.", "%{count} emails moved to the inbox.", count)
        when "mark_read", "mark_unread"
          read = action == "mark_read"
          count = @mail_account.set_read(conversations_of(messages, folder).to_a, read).size
          if read
            n_("%{count} email marked as read.", "%{count} emails marked as read.", count)
          else
            n_("%{count} email marked as unread.", "%{count} emails marked as unread.", count)
          end
        when "star", "unstar"
          starred = action == "star"
          count = @mail_account.set_starred(messages.to_a, starred).size
          nil
        when "move_to_folder"
          target_folder = @mail_account.folder_to_move_to(params[:target_folder])
          unless target_folder
            respond_to do |format|
              format.html { redirect_back fallback_location: tool_mails_path(@tool), notice: _("Invalid folder name.") }
              format.json { render json: { errors: [ "Invalid folder name" ] }, status: :unprocessable_entity }
            end
            return
          end

          result_folder = target_folder
          count = undoable(:put_back, conversations_of(messages, folder)) { @mail_account.move(_1, target_folder) }.size
          n_("%{count} email moved to %{folder}.", "%{count} emails moved to %{folder}.", count, folder: helpers.mail_folder_name(target_folder))
        when "delete"
          count = @mail_account.delete_for_good(conversations_of(messages, "trash").to_a).size
          n_("%{count} email permanently deleted.", "%{count} emails permanently deleted.", count)
        else
          respond_to do |format|
            format.html { redirect_back fallback_location: tool_mails_path(@tool), notice: _("Unknown action.") }
            format.json { render json: { errors: [ "Unknown action" ] }, status: :unprocessable_entity }
          end
          return
        end

        respond_to do |format|
          format.html { redirect_back fallback_location: tool_mails_path(@tool), notice: notice }
          format.json do
            payload = { action: action, count: count }
            payload[:folder] = result_folder if result_folder
            render json: payload
          end
        end
      end

      private

      def enqueue_select_all(action)
        unless ACTIONS.include?(action)
          respond_to do |format|
            format.html { redirect_back fallback_location: tool_mails_path(@tool), notice: _("Unknown action.") }
            format.json { render json: { errors: [ "Unknown action" ] }, status: :unprocessable_entity }
          end
          return
        end

        target_folder = nil
        if action == "move_to_folder"
          target_folder = @mail_account.folder_to_move_to(params[:target_folder])
          unless target_folder
            respond_to do |format|
              format.html { redirect_back fallback_location: tool_mails_path(@tool), notice: _("Invalid folder name.") }
              format.json { render json: { errors: [ "Invalid folder name" ] }, status: :unprocessable_entity }
            end
            return
          end
        end

        searching = ::Mails::SearchQuery.params_present?(params)
        raw_folder = params[:folder].presence
        folder = raw_folder ? (@mail_account.custom_folder_shown_as(raw_folder) || raw_folder) : "inbox"

        if !searching && folder == "all"
          respond_to do |format|
            format.html { redirect_back fallback_location: tool_mails_path(@tool), alert: _("Specify a folder or search query.") }
            format.json { render json: { error: "Specify a folder or search query." }, status: :unprocessable_entity }
          end
          return
        end

        if searching
          search_query = ::Mails::SearchQuery.from_params(params)
          raw_in = params[:in].presence || (raw_folder.presence || "all")
          in_folder = raw_in == "all" ? "all" : (@mail_account.custom_folder_shown_as(raw_in) || raw_in)
        end

        ids = @mail_account.select_all_message_ids(
          folder: (folder unless searching),
          query: (search_query if searching),
          in_folder: (in_folder if searching),
          expand_conversations: !%w[star unstar].include?(action)
        )
        count = ids.size
        max_id = ids.max

        no_undo = offer_select_all_undo(action, ids) if count.positive? && request.format.html?

        announce_no_change
        if count.positive?
          MailBulkActionJob.perform_later(
            @mail_account.id,
            action,
            folder: (folder unless searching),
            query: (search_query.raw if searching),
            in_folder: (in_folder if searching),
            target_folder: target_folder,
            user_id: Current.user&.id,
            access_token_id: Current.access_token&.id,
            time_zone: Time.zone.name,
            max_id: max_id
          )
        end

        notice = if count.zero?
          _("No matching emails.")
        elsif no_undo
          n_("Updating %{count} email in the background (no undo).", "Updating %{count} emails in the background (no undo).", count)
        else
          n_("Updating %{count} email in the background.", "Updating %{count} emails in the background.", count)
        end

        respond_to do |format|
          format.html { redirect_back fallback_location: tool_mails_path(@tool), notice: notice }
          format.json do
            payload = { action: action, count: count, queued: count.positive? }
            payload[:folder] = target_folder if target_folder
            render json: payload, status: count.positive? ? :accepted : :ok
          end
        end
      end

      def offer_select_all_undo(action, ids)
        undo_kind = SELECT_ALL_UNDO_KINDS[action]
        return false unless undo_kind
        return true if ids.size > MAX_UNDO_IDS

        places = select_all_undo_places(action, ids)
        return false if places.empty?

        token = ::Mails::Undo.new(@mail_account, undo_kind, places, user: Current.user).token
        if token
          offer_undo(tool_undo_path(@tool), params: { undo: token })
          false
        else
          true
        end
      end

      def select_all_undo_places(action, ids)
        scope = @mail_account.messages.where(id: ids)
        scope = case action
        when "archive"
          archived = scope.where(archived: false)
          @mail_account.archive_folder.present? ? archived.where.not(folder: @mail_account.archive_folder) : archived
        when "trash"
          scope.not_trashed
        when "junk"
          scope.not_draft.where.not(folder: ::Mails::Account::JUNK)
        when "not_junk"
          scope.junk
        else
          scope
        end
        scope.pluck(:id, :folder, :archived)
      end

      # A search over every folder ("all") has its conversations each in its own folder
      def conversations_of(messages, folder)
        by_folder = folder == "all" ? messages.group_by { |message| @mail_account.view_of(message) } : { folder => messages }
        @mail_account.messages.where(id: by_folder.flat_map { |each_folder, its| with_their_conversations(its, folder: each_folder).map(&:id) })
      end
    end
  end
end
