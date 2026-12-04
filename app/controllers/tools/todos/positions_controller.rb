# frozen_string_literal: true

module Tools
  module Todos
    class PositionsController < ApplicationController
      include ToolScoped

      allow_access_tokens

      def update
        Array(params[:list_ids]).each_with_index do |id, index|
          @tool.todo_lists.where(id: id).update_all(position: index)
        end
        lists = @tool.todo_lists.order(:position).map { { id: it.id, title: it.title, description: it.description, position: it.position } }
        render json: { success: true, lists: lists }
      end
    end
  end
end
