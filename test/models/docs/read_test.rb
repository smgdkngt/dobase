# frozen_string_literal: true

require "test_helper"

module Docs
  class ReadTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @document = docs_documents(:project_plan)
    end

    test "a document someone else edited after you read it has changed" do
      Docs::Read.record(@user, @document, at: 1.hour.ago)
      @document.update_columns(updated_by_id: users(:two).id, last_edited_at: Time.current)

      assert_includes Docs::Read.changed_ids(@user, [ @document ]), @document.id
    end

    test "reading it again takes the change away" do
      @document.update_columns(updated_by_id: users(:two).id, last_edited_at: 1.minute.ago)
      Docs::Read.record(@user, @document)

      assert_empty Docs::Read.changed_ids(@user, [ @document ])
    end

    test "your own edit is no change for you" do
      Docs::Read.record(@user, @document, at: 1.hour.ago)
      @document.update_columns(updated_by_id: @user.id, last_edited_at: Time.current)

      assert_empty Docs::Read.changed_ids(@user, [ @document ])
    end

    test "a document never read counts from when you joined the tool" do
      collaborators(:one_my_docs).update_columns(created_at: 1.hour.ago)
      @document.update_columns(updated_by_id: users(:two).id, last_edited_at: 2.hours.ago)
      assert_empty Docs::Read.changed_ids(@user, [ @document ])

      @document.update_columns(last_edited_at: 1.minute.ago)
      assert_includes Docs::Read.changed_ids(@user, [ @document ]), @document.id
    end

    test "recording twice keeps one row" do
      Docs::Read.record(@user, @document)
      Docs::Read.record(@user, @document)

      assert_equal 1, Docs::Read.where(user: @user, document: @document).count
    end
  end
end
