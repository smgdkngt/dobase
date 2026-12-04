# frozen_string_literal: true

module Tools
  module Files
    module Shares
      class FilesController < ApplicationController
        include ShareAuthentication

        before_action :require_folder_share

        def show
          @root_folder = @share.shareable
          @file = @root_folder.subtree_file(params[:id])
          return render_share_not_found unless @file

          @folder = @file.folder
          @breadcrumbs = @folder.breadcrumbs_from(@root_folder)
          @images = @folder.image_files
          @current_index = @images.index(@file)
        end
      end
    end
  end
end
