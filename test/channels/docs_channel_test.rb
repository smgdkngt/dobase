# frozen_string_literal: true

require "test_helper"

class DocsChannelTest < ActionCable::Channel::TestCase
  test "collaborators follow a docs tool" do
    stub_connection current_user: users(:one)

    subscribe tool_id: tools(:my_docs).id

    assert subscription.confirmed?
    assert_has_stream_for tools(:my_docs)
  end

  test "others and unknown tools are rejected" do
    stub_connection current_user: users(:two)
    subscribe tool_id: tools(:my_docs).id
    assert subscription.rejected?

    subscribe tool_id: 0
    assert subscription.rejected?
  end

  test "a page that listens asks who is writing where" do
    writing, stopped, stale = 3.times.map { |index| tools(:my_docs).documents.create!(title: "Document #{index}", created_by: users(:one)) }
    writing.update_columns(locked_by_id: users(:one).id, locked_at: Time.current)
    stale.update_columns(locked_by_id: users(:one).id, locked_at: 1.day.ago)

    stub_connection current_user: users(:one)
    subscribe tool_id: tools(:my_docs).id
    perform :request_editing

    assert_equal({ "type" => "editing", "documents" => [ { "document_id" => writing.id, "user_name" => users(:one).name } ] }, transmissions.last)
  end
end
