# frozen_string_literal: true

module Tools
  module Mails
    class BulkActionsController < ApplicationController
      include ToolScoped
      include NextMailNavigation

      allow_access_tokens

      # Each selected message can queue an IMAP job. Select-all in the mail list only covers the current page.
      MAX_MESSAGES = 200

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

        message_ids = Array.wrap(params[:message_ids])
        action = params[:action_type]

        if action == "delete" && access_token_request?
          render json: { error: "This action isn't available to access tokens" }, status: :forbidden
          return
        end

        if message_ids.size > MAX_MESSAGES
          respond_to do |format|
            format.html { redirect_back fallback_location: tool_mails_path(@tool), alert: _("Select up to %{count} emails at a time.", count: MAX_MESSAGES) }
            format.json { render json: { error: "Select up to #{MAX_MESSAGES} emails at a time." }, status: :unprocessable_entity }
          end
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
          messages = conversations_of(messages, folder).where(read: !read)
          messages.where.not(uid: nil).find_each do |message|
            ImapSyncJob.perform_later(@mail_account.id, read ? "mark_as_read" : "mark_as_unread", message.uid, message.folder || "INBOX")
          end
          count = messages.update_all(read: read)
          if read
            n_("%{count} email marked as read.", "%{count} emails marked as read.", count)
          else
            n_("%{count} email marked as unread.", "%{count} emails marked as unread.", count)
          end
        when "star", "unstar"
          starred = action == "star"
          messages.where(starred: !starred).find_each do |message|
            message.set_starred!(starred)
            count += 1
          end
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

      # A search over every folder ("all") has its conversations each in its own folder
      def conversations_of(messages, folder)
        by_folder = folder == "all" ? messages.group_by { |message| @mail_account.view_of(message) } : { folder => messages }
        @mail_account.messages.where(id: by_folder.flat_map { |each_folder, its| with_their_conversations(its, folder: each_folder).map(&:id) })
      end
    end
  end
end
