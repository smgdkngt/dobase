# frozen_string_literal: true

module Tools
  class TrashesController < ApplicationController
    allow_access_tokens only: :show

    def show
      @tools = current_user.deleted_owned_tools.includes(:tool_type).recently_deleted

      respond_to do |format|
        format.html
        format.json
      end
    end

    def destroy
      current_user.deleted_owned_tools.find_each(&:destroy)
      redirect_to tools_trash_path, notice: _("Trash emptied.")
    end
  end
end
