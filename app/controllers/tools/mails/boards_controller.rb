# frozen_string_literal: true

module Tools
  module Mails
    class BoardsController < ApplicationController
      include ToolScoped

      allow_access_tokens only: :show
      before_action :require_mail_account

      def show
        @mail_account = @tool.mail_account
        remember_mail_view("board") if request.format.html? && !access_token_request?

        @board = ::Mails::Board.new(@mail_account, more: params[:more], limit: params[:limit])
        @columns = @board.columns
        @active_column = params[:column].to_s.presence_in(::Mails::Board::COLUMNS) || ::Mails::Board::COLUMNS.first
      end

      private

      def require_mail_account
        return if @tool.mail_account

        respond_to do |format|
          format.html do
            if @tool.owned_by?(current_user)
              redirect_to new_tool_mails_account_path(@tool)
            else
              render "tools/account_not_connected"
            end
          end
          format.json { render json: { error: "Mail account not configured" }, status: :not_found }
        end
      end

      def remember_mail_view(view)
        collaborator = @tool.collaborators.find_by(user: current_user)
        collaborator.update_column(:mail_view, view) if collaborator && collaborator.mail_view != view
      end
    end
  end
end
