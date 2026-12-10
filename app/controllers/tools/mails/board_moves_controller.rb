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
          return render_move_error(_("Invalid column"))
        end

        to_unarchive = []
        if @column == "new"
          thread_messages = @mail_account.messages_in_thread(@message.thread_key).not_trashed.not_draft.to_a
          unless ::Mails::Board.can_move_to_new?(@mail_account, thread_messages)
            return render_move_error(_("Only conversations from the inbox or archive can be moved to New."), error_code: "not_in_inbox")
          end
          to_unarchive = ::Mails::Board.unarchivable_for_new(@mail_account, thread_messages) unless ::Mails::Board.in_inbox?(thread_messages)
        end

        status = ::Mails::Board.status_for_column(@column)
        undo = nil

        ActiveRecord::Base.transaction do
          @mail_account.unarchive(to_unarchive) if to_unarchive.any?

          if @column == "done" && @mail_account.archive_on_done?
            archivable = archivable_messages_for_done
            undo = ::Mails::Undo.record(@mail_account, :unarchive, archivable, user: Current.user) { @mail_account.archive(_1) } if archivable.any?
          end

          @note = @mail_account.notes.create!(
            thread_key: @message.thread_key,
            user: current_user,
            body: "",
            status: status
          )
        end

        @archived = undo&.any? || false
        @status = @note.active_status

        if @archived && !access_token_request?
          token = undo.token
          offer_undo(tool_undo_path(@tool), params: { undo: token }) if token
        end

        respond_to do |format|
          format.html do
            options = @archived ? { notice: _("Email archived.") } : {}
            redirect_to tool_mails_board_path(@tool, column: params[:tab].presence), **options
          end
          format.json do
            if @archived && !access_token_request?
              I18n.with_locale(browser_locale) { flash[:notice] = _("Email archived.") }
            end
            render :show
          end
        end
      end

      private

      def archivable_messages_for_done
        @mail_account.messages_in_thread(@message.thread_key)
          .not_trashed.not_draft.not_archived
          .where("mail_messages.folder IS NULL OR mail_messages.folder NOT IN (?)", [ ::Mails::Account::TRASH, ::Mails::Account::JUNK, "Sent" ])
          .to_a
      end

      def render_move_error(error, error_code: nil)
        respond_to do |format|
          format.html { redirect_to tool_mails_board_path(@tool, column: params[:tab].presence), alert: error }
          format.json do
            payload = { errors: [ error ] }
            payload[:error_code] = error_code if error_code
            render json: payload, status: :unprocessable_entity
          end
        end
      end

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
