# frozen_string_literal: true

module Profiles
  class DeletionsController < ApplicationController
    def new
      @user = current_user
      @sole_owned_shared_tools = @user.sole_owned_shared_tools.to_a
      @affected_people_count = @user.sole_owned_shared_collaborator_count(@sole_owned_shared_tools)
    end
  end
end
