# frozen_string_literal: true

module Tools
  module Todos
    module Items
      class CommentsController < ApplicationController
        include ToolScoped

        allow_access_tokens except: :edit
        before_action :set_item
        before_action :set_comment, only: %i[show edit update destroy]
        before_action :ensure_author, only: %i[edit update]
        before_action :ensure_author_or_owner, only: :destroy

        def show
          respond_to do |format|
            format.html { render layout: false }
            format.json
          end
        end

        def edit
          @collaborators = @tool.users
          render layout: false
        end

        def create
          body = resolve_rich_text(params[:body], params[:body_format])
          @comment = @item.comments.new(user: current_user, body: body)

          respond_to do |format|
            if @comment.save
              format.html { redirect_to tool_todo_item_path(@tool, @item) }
              format.json { render :show, status: :created }
            else
              format.html { redirect_to tool_todo_item_path(@tool, @item) }
              format.json { render json: { errors: @comment.errors.full_messages }, status: :unprocessable_entity }
            end
          end
        end

        def update
          body = comment_body
          if body.nil?
            respond_to do |format|
              format.html { head :bad_request }
              format.json { render json: { error: "Missing body" }, status: :bad_request }
            end
            return
          end

          @comment.body = body
          if @comment.valid?
            if @comment.body_changed?
              @comment.stamp_access_token
              @comment.save!
            end
            respond_to do |format|
              format.html { render :show, layout: false }
              format.json { render :show }
            end
          else
            respond_to do |format|
              format.html do
                @collaborators = @tool.users
                render :edit, layout: false, status: :unprocessable_entity
              end
              format.json { render json: { errors: @comment.errors.full_messages }, status: :unprocessable_entity }
            end
          end
        end

        def destroy
          @comment.destroy!

          respond_to do |format|
            format.html { redirect_to tool_todo_item_path(@tool, @item) }
            format.json { head :no_content }
          end
        end

        private

        def set_item
          @item = ::Todos::Item.joins(:list).where(todo_lists: { tool_id: @tool.id }).find(params[:item_id])
        end

        def set_comment
          @comment = @item.comments.find(params[:id])
        end

        def comment_body
          return params[:body] if params.key?(:body)

          params[:comment][:body] if params[:comment].is_a?(ActionController::Parameters) && params[:comment].key?(:body)
        end

        def ensure_author
          forbid _("Only the author can edit this comment") unless @comment.user_id == current_user.id
        end

        def ensure_author_or_owner
          unless @comment.user_id == current_user.id || @tool.owned_by?(current_user)
            forbid _("Only the author or an owner can delete this comment")
          end
        end

        def forbid(message)
          respond_to do |format|
            format.any { head :forbidden }
            format.json { render json: { error: message }, status: :forbidden }
          end
        end
      end
    end
  end
end
