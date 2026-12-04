# frozen_string_literal: true

module Tools
  module Files
    module Items
      class SharesController < ApplicationController
        include ToolScoped

        # Tokens can see a public link but not create or remove one: a link made
        # with a leaked token would outlive revoking it.
        allow_access_tokens only: :show
        before_action :set_file
        restrict_in_demo only: %i[create update]

        def show
          @share = @file.share

          respond_to do |format|
            format.html { render partial: "tools/files/shares/form", locals: form_locals, layout: false }
            format.json do
              if @share
                render :show
              else
                render json: { error: "This file has no share link" }, status: :not_found
              end
            end
          end
        end

        def create
          @share = @file.share || @file.build_share(created_by: Current.user)
          @share.assign_attributes(share_params)

          if @share.save
            render_form(just_created: true)
          else
            render_form(errors: @share.errors.full_messages, status: :unprocessable_entity)
          end
        end

        def update
          @share = @file.share
          raise ActiveRecord::RecordNotFound unless @share

          if @share.update_settings(
            expires_at: params[:expires_at],
            password: params[:password],
            remove_password: params[:remove_password],
            expires_at_present: params.key?(:expires_at)
          )
            render_form(saved: true)
          else
            render_form(errors: @share.errors.full_messages, status: :unprocessable_entity)
          end
        end

        def destroy
          @file.share&.destroy
          redirect_to tool_files_item_path(@tool, @file), notice: _("Share removed")
        end

        private

        def set_file
          @file = @tool.file_items.active.find(params[:item_id])
        end

        def share_params
          params.permit(:expires_at, :password)
        end

        def form_locals(extra = {})
          { share: @share, shareable: @file, share_url: tool_files_item_share_path(@tool, @file) }.merge(extra)
        end

        def render_form(status: :ok, **extra)
          locals = form_locals(extra)
          respond_to do |format|
            format.turbo_stream do
              @file.reload
              render turbo_stream: [
                turbo_stream.replace(::Files::Share.frame_id(@file), partial: "tools/files/shares/form", locals: locals),
                turbo_stream.replace("file_#{@file.id}_share_button", partial: "tools/files/items/share_button", locals: { tool: @tool, file: @file }),
                turbo_stream.replace("file_#{@file.id}_sharing_panel", partial: "tools/files/items/sharing_panel", locals: { file: @file })
              ], status: status
            end
            format.html { render partial: "tools/files/shares/form", locals: locals, status: status, layout: false }
          end
        end
      end
    end
  end
end
