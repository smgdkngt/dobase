# frozen_string_literal: true

class AssignedController < ApplicationController
  allow_access_tokens

  def show
    @work = AssignedWork.new(Current.user, due: params[:due], kind: params[:kind], mine: params[:mine])

    respond_to do |format|
      format.html
      format.json
    end
  end
end
