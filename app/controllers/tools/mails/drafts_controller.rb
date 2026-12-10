# frozen_string_literal: true

module Tools
  module Mails
    class DraftsController < ApplicationController
      include ToolScoped
      include TakesDropped

      allow_access_tokens
      before_action :set_mail_account
      before_action :set_draft, only: :update

      # POST /tools/:tool_id/mails/drafts
      def create
        @draft = @mail_account.new_draft(**draft_params)
        # Something dragged onto the mail tool: a mail about it, its files attached
        @draft.take(dropped, base_url: request.base_url) if dropped
        # A forward keeps the attachments of the mail it forwards, only from this account's own
        # mail. The pictures in a quote's text go along with the quote.
        if params[:forward_attachment_ids].present?
          @draft.copy_attachments(@mail_account.attachments.where(id: params[:forward_attachment_ids])
            .where.not(id: ::Mails::Quote.of(@draft)&.image_ids).includes(file_attachment: :blob))
        end

        if @draft.save
          sync_to_server
          respond_to do |format|
            format.html { redirect_to new_tool_mail_path(@tool, draft_id: @draft.id, folder: params[:folder].presence, from: params[:from].presence, open: params[:open].presence), notice: _("Draft saved."), status: :see_other }
            format.json { render :show, status: :created }
          end
        else
          respond_to do |format|
            format.html { redirect_to new_tool_mail_path(@tool, folder: params[:folder].presence, from: params[:from].presence, open: params[:open].presence), alert: _("Could not save draft."), status: :see_other }
            format.json { render json: { errors: @draft.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      # PATCH /tools/:tool_id/mails/drafts/:id
      def update
        saved = @draft.with_lock do
          # Sent or deleted since it was looked up (Send pressed while a save from the compose
          # page was on its way): it isn't a draft to write to any more
          raise ActiveRecord::RecordNotFound unless @draft.draft? && !@draft.trashed?

          @draft.assign_attributes(draft_params)
          @draft.sent_at = Time.current
          # Files taken off in the compose form
          @draft.remove_attachments(params[:remove_attachment_ids]) if params[:remove_attachment_ids].present?
          @draft.save
        end

        if saved
          sync_to_server
          respond_to do |format|
            format.html { redirect_to new_tool_mail_path(@tool, draft_id: @draft.id, folder: params[:folder].presence, from: params[:from].presence, open: params[:open].presence), notice: _("Draft saved."), status: :see_other }
            format.json { render :show }
          end
        else
          respond_to do |format|
            format.html { redirect_to new_tool_mail_path(@tool, draft_id: @draft.id, folder: params[:folder].presence, from: params[:from].presence, open: params[:open].presence), alert: _("Could not save draft."), status: :see_other }
            format.json { render json: { errors: @draft.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      private

      # The compose page saves by itself while someone writes (autosave, compose_controller.js):
      # the draft here is current at once, its copy on the server waits for a pause in the writing
      def sync_to_server
        if params[:autosave].present?
          # Every few seconds while someone writes, and no other page shows a draft as it
          # changes: the other open mailboxes aren't told to draw themselves again
          announce_no_change
          SyncDraftJob.after_autosave(@draft)
        else
          SyncDraftJob.perform_later(@draft.id)
        end
      end

      def set_mail_account
        @mail_account = @tool.mail_account
        return if @mail_account

        respond_to do |format|
          format.html { redirect_to new_tool_mails_account_path(@tool), alert: _("Please configure your mail account first.") }
          format.json { render json: { error: "Mail account not configured" }, status: :not_found }
        end
      end

      def set_draft
        @draft = @mail_account.messages.drafts.find(params[:id])
      end

      # Only the fields that were sent: the compose form sends all of them, API
      # clients may send just the ones they change.
      def draft_params
        attributes = {}
        attributes[:to_addresses] = address_list(params[:to]).to_json if params.key?(:to)
        attributes[:cc_addresses] = address_list(params[:cc]).presence&.to_json if params.key?(:cc)
        attributes[:bcc_addresses] = address_list(params[:bcc]).presence&.to_json if params.key?(:bcc)
        attributes[:subject] = params[:subject] if params.key?(:subject)
        if params.key?(:body)
          html = resolve_rich_text(params[:body], params[:body_format], table_class: ::Mails::OutgoingHtml::TABLE_CLASS)
          attributes[:body_html] = html
          attributes[:body_plain] = ::Mails::PlainText.from_html(html)
        end
        attributes[:in_reply_to] = params[:in_reply_to] if params.key?(:in_reply_to)
        # The mail it answers or forwards, quoted below its text; only this account's own mail.
        # Named without quote_html, it's quoted as it was written.
        if params.key?(:quoted_message_id)
          attributes[:quoted_message] = @mail_account.messages.find_by(id: params[:quoted_message_id].presence)
          attributes[:quote_html] = nil
        end
        # The quote as it was changed while writing: a part taken out of it
        attributes[:quote_html] = params[:quote_html] if params.key?(:quote_html)
        attributes
      end

      # The addresses; a name one was written with is the account's to remember
      def address_list(value)
        recipients = ::Mails::Recipient.parse(value)
        @mail_account.remember_names(recipients)
        recipients.map(&:address)
      end
    end
  end
end
