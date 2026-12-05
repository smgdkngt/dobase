# frozen_string_literal: true

module Tools
  module Mails
    class ContactsController < ApplicationController
      include ToolScoped

      wrap_parameters false
      allow_access_tokens
      before_action :require_mail_account
      before_action :set_contact, only: %i[update destroy]

      # Who an address field offers for what is typed in it: the rows of its list for the
      # compose page, the same people as JSON for the API
      def index
        respond_to do |format|
          format.html do
            suggestions = ::Mails::RecipientSuggestions.new(@mail_account).search(params[:q])
            render partial: "tools/mails/recipient_suggestions", locals: { suggestions: suggestions, query: params[:q].to_s.strip }
          end
          format.json do
            if params[:q].present?
              suggestions = ::Mails::RecipientSuggestions.new(@mail_account).search(params[:q])
              render json: suggestions.map { |suggestion| { email_address: suggestion.address, name: suggestion.name } }
            else
              render json: @mail_account.contacts.alphabetical.map { |contact| contact_json(contact) }
            end
          end
        end
      end

      def update
        if @contact.update(contact_params)
          respond_to do |format|
            format.html { redirect_to edit_tool_path(@tool, tab: "contacts"), notice: _("Contact updated.") }
            format.json { render json: contact_json(@contact) }
          end
        else
          respond_to do |format|
            format.html { redirect_to edit_tool_path(@tool, tab: "contacts"), alert: @contact.errors.full_messages.first }
            format.json { render json: { errors: @contact.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def destroy
        @contact.destroy
        respond_to do |format|
          format.html { redirect_to edit_tool_path(@tool, tab: "contacts"), notice: _("Contact removed.") }
          format.json { head :no_content }
        end
      end

      private

      def require_mail_account
        @mail_account = @tool.mail_account
        return if @mail_account

        respond_to do |format|
          format.html { redirect_to new_tool_mails_account_path(@tool), alert: _("Please configure your mail account first.") }
          format.json { render json: { error: "Mail account not configured" }, status: :not_found }
        end
      end

      def set_contact
        @contact = @mail_account.contacts.find(params[:id])
      end

      def contact_params
        params.fetch(:mails_contact, params).permit(:name)
      end

      def contact_json(contact)
        {
          id: contact.id,
          email_address: contact.email_address,
          name: contact.name,
          times_contacted: contact.times_contacted,
          last_contacted_at: contact.last_contacted_at
        }
      end
    end
  end
end
