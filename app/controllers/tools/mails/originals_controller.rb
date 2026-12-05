# frozen_string_literal: true

module Tools
  module Mails
    class OriginalsController < ApplicationController
      include ToolScoped

      RAW_PREVIEW_LIMIT = 512.kilobytes

      allow_access_tokens only: :show
      restrict_in_demo only: :show
      skip_after_action :track_last_visited_path

      before_action :require_mail_account
      before_action :set_message

      def show
        raw = ImapSyncService.new(@mail_account).fetch_raw_email(@message)
        if raw.nil?
          render_not_found_on_server
          return
        end

        respond_to do |format|
          format.eml do
            send_data raw, filename: @message.eml_filename, type: "message/rfc822", disposition: "attachment"
          end
          format.any(:json, :html) do
            @raw_size = raw.bytesize
            @truncated = @raw_size > RAW_PREVIEW_LIMIT
            @raw_text = utf8_text(@truncated ? raw.byteslice(0, RAW_PREVIEW_LIMIT) : raw)
          end
        end
      rescue ImapSyncService::ConnectionError, ImapSyncService::AuthenticationError => error
        render_fetch_error(error)
      end

      private

      def require_mail_account
        @mail_account = @tool.mail_account
        return if @mail_account

        respond_to do |format|
          format.json { render json: { error: "Mail account not configured" }, status: :not_found }
          format.eml { head :not_found }
          format.html { redirect_to tool_mails_path(@tool), alert: _("Please configure your mail account first.") }
        end
      end

      def set_message
        @message = @mail_account.messages.find(params[:mail_id])
      end

      def utf8_text(raw)
        raw.dup.force_encoding(Encoding::UTF_8).scrub
      end

      def render_not_found_on_server
        respond_to do |format|
          format.json { render json: { error: "Original message not found on the mail server" }, status: :not_found }
          format.eml do
            if access_token_request?
              head :not_found
            else
              redirect_back_or_to tool_mail_path(@tool, @message), alert: _("This message wasn't found on the mail server.")
            end
          end
          format.html do
            @error = _("This message wasn't found on the mail server.")
            render :show, status: (turbo_frame_request? ? :ok : :not_found)
          end
        end
      end

      def render_fetch_error(error)
        reason = ::Mails::ConnectionProblem.in_words(error.message)
        respond_to do |format|
          format.json { render json: { error: error.message }, status: :bad_gateway }
          format.eml do
            if access_token_request?
              head :bad_gateway
            else
              redirect_back_or_to tool_mail_path(@tool, @message), alert: _("Couldn't fetch the original message: %{reason}", reason: reason)
            end
          end
          format.html do
            @error = _("Couldn't fetch the original message: %{reason}", reason: reason)
            render :show, status: (turbo_frame_request? ? :ok : :bad_gateway)
          end
        end
      end
    end
  end
end
