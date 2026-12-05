# frozen_string_literal: true

module Workspaces
  class HintsController < ApplicationController
    def destroy
      current_user.update_column(:workspace_hint_dismissed_at, Time.current)

      respond_to do |format|
        format.json { head :no_content }
        format.html { redirect_to workspace_path }
      end
    end
  end
end
