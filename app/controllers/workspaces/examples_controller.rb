# frozen_string_literal: true

module Workspaces
  class ExamplesController < ApplicationController
    def create
      first_tool = nil
      result = current_user.with_lock do
        if current_user.accessible_tools.exists?
          :has_tools
        else
          workspace = example_workspace
          if Demo.enabled? && current_user.owned_tools.count + workspace.tool_count > Demo::MAX_TOOLS_PER_VISITOR
            :limit_reached
          else
            first_tool = Demo.allowing_uploads { workspace.build }
            current_user.update_column(:last_visited_path, tool_board_path(first_tool))
            :created
          end
        end
      end

      case result
      when :created
        redirect_to tool_board_path(first_tool), notice: _("Your example workspace is ready.")
      when :limit_reached
        refuse_in_demo(_("That's as many tools as the demo holds."), status: :unprocessable_entity)
      else
        redirect_to root_path
      end
    end

    private

    def example_workspace
      if Demo.enabled? && (teammates = Demo.teammates_of(current_user).order(:id).to_a).any?
        Demo::Workspace.new(current_user, teammates: teammates)
      else
        Demo::Workspace.new(current_user, solo: true)
      end
    end
  end
end
