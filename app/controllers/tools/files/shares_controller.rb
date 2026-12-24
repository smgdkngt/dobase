# frozen_string_literal: true

module Tools
  module Files
    class SharesController < ApplicationController
      include ShareAuthentication

      def show
        if @share.folder?
          @root_folder = @share.shareable
          @folder = @root_folder.subtree_folder(params[:folder_id])
          return render_share_not_found unless @folder

          @breadcrumbs = @folder.breadcrumbs_from(@root_folder)
          @folders = ::Files::NaturalOrder.sort(@folder.children.active)
          @files = ::Files::NaturalOrder.sort(@folder.files.active.with_attached_file)
          @images = @files.select(&:image?)
        else
          @file = @share.shareable
        end
      end
    end
  end
end
