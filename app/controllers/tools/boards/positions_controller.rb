# frozen_string_literal: true

module Tools
  module Boards
    class PositionsController < ApplicationController
      include ToolScoped

      allow_access_tokens

      def update
        Array(params[:column_ids]).each_with_index do |id, index|
          @tool.board.columns.where(id: id).update_all(position: index)
        end
        columns = @tool.board.columns.order(:position).map { { id: it.id, name: it.name, position: it.position } }
        render json: { success: true, columns: columns }
      end
    end
  end
end
