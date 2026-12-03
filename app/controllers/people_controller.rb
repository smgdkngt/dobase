# frozen_string_literal: true

class PeopleController < ApplicationController
  include AdminAuthorization

  def index
    @users = User.order(Arel.sql("deactivated_at IS NOT NULL"), admin: :desc, first_name: :asc, last_name: :asc, id: :asc)
    @pending_invitations = AccountInvitation.active.includes(:invited_by).order(created_at: :desc)
    @open_registration = Installation.open_registration?
  end
end
