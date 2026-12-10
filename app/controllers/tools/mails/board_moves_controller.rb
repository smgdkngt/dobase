# frozen_string_literal: true

module Tools
  module Mails
    class BoardMovesController < ApplicationController
      include ToolScoped

      wrap_parameters false
      allow_access_tokens

      before_action :require_mail_account
      before_action :set_message
      before_action :reject_draft

      def create
        @column = params[:column].to_s
        unless ::Mails::Board.valid_column?(@column)
          error = _("Invalid column")
          respond_to do |format|
            format.html { redirect_to tool_mails_board_path(@tool, column: params[:tab].presence), alert: error }
            format.json { render json: { errors: [ error ] }, status: :unprocessable_entity }
          end
          return
        end

        status = ::Mails::Board.status_for_column(@column)
        @note = @mail_account.notes.create!(
          thread_key: @message.thread_key,
          user: current_user,
          body: _("Status: %{status}", status: ::Mails::Board.column_label(@column)),
          status: status
        )

        @archived = false
        if @column == "done" && @mail_account.archive_on_done?
          archivable = @mail_account.messages_in_thread(@message.thread_key)
            .not_trashed.not_draft.not_archived
            .where("mail_messages.folder IS NULL OR mail_messages.folder NOT IN (?)", [ ::Mails::Account::TRASH, ::Mails::Account::JUNK, "Sent" ])
            .to_a
          @archived = @mail_account.archive(archivable).any?
        end

        @status = @note.active_status

        respond_to do |format|
          format.html { redirect_to tool_mails_board_path(@tool, column: params[:tab].presence) }
          format.json { render :show }
        end
      end

      private

      def require_mail_account
        return if @tool.mail_account

        respond_to do |format|
          format.html { redirect_to tool_mails_path(@tool) }
          format.json { render json: { error: "Mail account not configured" }, status: :not_found }
        end
      end

      def set_message
        @mail_account = @tool.mail_account
        @message = @mail_account.messages.find(params[:mail_id])
      end

      def reject_draft
        return unless @message.draft?

        error = _("Notes can't be added to a draft.")
        respond_to do |format|
          format.html { redirect_to tool_mails_board_path(@tool), alert: error }
          format.json { render json: { errors: [ error ] }, status: :unprocessable_entity }
        end
      end
    end
  end
end
