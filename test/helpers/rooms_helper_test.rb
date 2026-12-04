# frozen_string_literal: true

require "test_helper"

class RoomsHelperTest < ActionView::TestCase
  include ApplicationHelper
  include RoomsHelper

  test "room_participants_summary formats zero, one, two, three, and four+ participants" do
    marcus = User.new(first_name: "Marcus", last_name: "Bell")
    priya = User.new(first_name: "Priya", last_name: "Nair")
    sam = User.new(first_name: "Sam", last_name: "Lee")
    eva = User.new(first_name: "Eva", last_name: "Park")

    assert_equal "", room_participants_summary([])
    assert_equal "Marcus is in the call", room_participants_summary([ marcus ])
    assert_equal "Marcus and Priya are in the call", room_participants_summary([ marcus, priya ])
    assert_equal "Marcus, Priya, and Sam are in the call", room_participants_summary([ marcus, priya, sam ])
    assert_equal "Marcus, Priya and 2 more are in the call", room_participants_summary([ marcus, priya, sam, eva ])
  end

  test "room_participants_summary uses full names when first names collide" do
    one = User.new(first_name: "Marcus", last_name: "Bell")
    two = User.new(first_name: "Marcus", last_name: "Chen")

    assert_equal "Marcus Bell and Marcus Chen are in the call", room_participants_summary([ one, two ])
  end
end
