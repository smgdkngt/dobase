# frozen_string_literal: true

module Tools
  class DocsController < ApplicationController
    include ToolScoped

    allow_access_tokens

    PER_PAGE = 30

    def show
      @query = params[:q].to_s.strip.presence
      scope = @tool.documents.active.search(@query)
      @total_count = scope.count
      @total_pages = (@total_count / PER_PAGE.to_f).ceil
      @page = (params[:page] || 1).to_i.clamp(1, [ @total_pages, 1 ].max)
      @documents = scope.includes(:updated_by, :locked_by).ordered.offset((@page - 1) * PER_PAGE).limit(PER_PAGE).to_a
      @changed = ::Docs::Read.changed_ids(current_user, @documents)

      respond_to do |format|
        format.html do
          @trash_count = @tool.documents.trashed.count
          @view_mode = params[:view].presence_in(%w[grid list]) || cookies[:docs_view] || "list"

          if params[:view].present? && params[:view] != cookies[:docs_view]
            cookies[:docs_view] = { value: params[:view], expires: 1.year.from_now }
          end
        end
        format.json
      end
    end
  end
end
