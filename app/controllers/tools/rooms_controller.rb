# frozen_string_literal: true

module Tools
  class RoomsController < ApplicationController
    include ToolScoped

    def show
      @room = @tool.room
      @active_users = @room.active_users.reject { |user| user.id == current_user.id }
    end
  end
end
