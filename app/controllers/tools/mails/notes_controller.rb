# frozen_string_literal: true

module Tools
  module Mails
    class NotesController < ApplicationController
      include ToolScoped

      wrap_parameters false
      allow_access_tokens

      before_action :require_mail_account
      before_action :set_message
      before_action :reject_draft, only: :create
      before_action :set_note, only: :destroy
      before_action :ensure_author_or_owner, only: :destroy

      def index
        @notes = @message.notes.includes(:user).to_a
        status_note = ::Mails::Note.status_note_from(@notes)
        @status = ::Mails::Note.resolve_status(status_note) { @message.synced_status }
        @status_stale = ::Mails::Note.status_stale?(status_note, @message.conversation, account: @mail_account)

        respond_to do |format|
          format.html { redirect_to tool_mail_path(@tool, @message, folder: params[:folder].presence) }
          format.json
        end
      end

      def create
        @note = @mail_account.notes.new(
          thread_key: @message.thread_key,
          user: current_user,
          body: note_param(:body),
          status: note_param(:status)
        )

        respond_to do |format|
          if @note.save
            format.html { redirect_to note_return_path }
            format.json { render :show, status: :created }
          else
            format.html { redirect_to note_return_path, alert: @note.errors.full_messages.to_sentence }
            format.json { render json: { errors: @note.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def destroy
        @note.destroy!

        respond_to do |format|
          format.html { redirect_to note_return_path }
          format.json { head :no_content }
        end
      end

      private

      def note_return_path
        notes = params[:notes] == "open" ? "open" : nil
        if params[:from] == "board"
          tool_mails_board_path(
            @tool,
            open: @message.id,
            folder: params[:folder].presence,
            column: params[:column].presence,
            tab: params[:tab].presence,
            notes: notes
          )
        else
          tool_mail_path(
            @tool,
            @message,
            folder: params[:folder].presence,
            from: params[:from].presence,
            tab: params[:tab].presence,
            notes: notes
          )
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
          format.html { redirect_back_or_to tool_mails_path(@tool, folder: params[:folder].presence || "drafts"), alert: error }
          format.json { render json: { errors: [ error ] }, status: :unprocessable_entity }
        end
      end

      def set_note
        @note = @message.notes.find(params[:id])
      end

      def note_param(key)
        return params[key] if params.key?(key)

        params[:note][key] if params[:note].is_a?(ActionController::Parameters) && params[:note].key?(key)
      end

      def ensure_author_or_owner
        return if @note.user_id == current_user.id || @tool.owned_by?(current_user)

        respond_to do |format|
          format.any { head :forbidden }
          format.json { render json: { error: _("Only the author or an owner can delete this note") }, status: :forbidden }
        end
      end
    end
  end
end
