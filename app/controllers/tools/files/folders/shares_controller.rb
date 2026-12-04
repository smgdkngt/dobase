# frozen_string_literal: true

module Tools
  module Files
    module Folders
      class SharesController < ApplicationController
        include ToolScoped

        # Tokens can see a public link but not create or remove one: a link made
        # with a leaked token would outlive revoking it.
        allow_access_tokens only: :show
        before_action :set_folder
        restrict_in_demo only: %i[create update]

        def show
          @share = @folder.share

          respond_to do |format|
            format.html { render partial: "tools/files/shares/form", locals: form_locals, layout: false }
            format.json do
              if @share
                render :show
              else
                render json: { error: "This folder has no share link" }, status: :not_found
              end
            end
          end
        end

        def create
          @share = @folder.share || @folder.build_share(created_by: Current.user)
          @share.assign_attributes(share_params)

          if @share.save
            render_form(just_created: true)
          else
            render_form(errors: @share.errors.full_messages, status: :unprocessable_entity)
          end
        end

        def update
          @share = @folder.share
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
          @folder.share&.destroy
          redirect_to tool_files_path(@tool, folder_id: @folder.parent_id), notice: _("Share removed")
        end

        private

        def set_folder
          @folder = @tool.file_folders.active.find(params[:folder_id])
        end

        def share_params
          params.permit(:expires_at, :password)
        end

        def form_locals(extra = {})
          { share: @share, shareable: @folder, share_url: tool_files_folder_share_path(@tool, @folder) }.merge(extra)
        end

        def render_form(status: :ok, **extra)
          locals = form_locals(extra)
          respond_to do |format|
            format.turbo_stream { render turbo_stream: turbo_stream.replace(::Files::Share.frame_id(@folder), partial: "tools/files/shares/form", locals: locals), status: status }
            format.html { render partial: "tools/files/shares/form", locals: locals, status: status, layout: false }
          end
        end
      end
    end
  end
end
