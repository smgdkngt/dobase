# frozen_string_literal: true

module Tools
  module Mails
    class LabelsController < ApplicationController
      include ToolScoped

      wrap_parameters false
      allow_access_tokens

      before_action :require_mail_account
      before_action :set_message

      def create
        @label = @mail_account.add_label(@message, label_param(:name))
        @labels = @message.labels.pluck(:name)

        respond_to do |format|
          format.html { redirect_to tool_mail_path(@tool, @message, folder: params[:folder].presence) }
          format.json { render :show, status: :created }
        end
      rescue ActiveRecord::RecordInvalid => e
        respond_to do |format|
          format.html { redirect_to tool_mail_path(@tool, @message, folder: params[:folder].presence), alert: e.record.errors.full_messages.to_sentence }
          format.json { render json: { errors: e.record.errors.full_messages }, status: :unprocessable_entity }
        end
      end

      def destroy
        @mail_account.remove_label(@message, params[:name])

        respond_to do |format|
          format.html { redirect_to tool_mail_path(@tool, @message, folder: params[:folder].presence) }
          format.json { head :no_content }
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

      def label_param(key)
        return params[key] if params.key?(key)

        params[:label][key] if params[:label].is_a?(ActionController::Parameters) && params[:label].key?(key)
      end
    end
  end
end
