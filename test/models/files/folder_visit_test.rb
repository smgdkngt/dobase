# frozen_string_literal: true

require "test_helper"

module Files
  class FolderVisitTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @folder = file_folders(:photos)
      collaborators(:one_my_files).update_columns(created_at: 1.day.ago)
    end

    def add_file(by:, at: Time.current)
      @folder.tool.file_items.create!(folder: @folder, name: "new-#{SecureRandom.hex(3)}.txt", created_by: by, created_at: at,
        file: { io: StringIO.new("hi"), filename: "new.txt", content_type: "text/plain" })
    end

    test "a file someone else added after your visit makes the folder new" do
      Files::FolderVisit.record(@user, @folder, at: 1.hour.ago)
      add_file(by: users(:two))

      assert_includes Files::FolderVisit.with_new_files(@user, [ @folder ]), @folder.id
    end

    test "visiting it again takes that away" do
      add_file(by: users(:two), at: 1.minute.ago)
      Files::FolderVisit.record(@user, @folder)

      assert_empty Files::FolderVisit.with_new_files(@user, [ @folder ])
    end

    test "your own file is nothing new for you" do
      Files::FolderVisit.record(@user, @folder)
      add_file(by: @user, at: 1.minute.from_now)

      assert_empty Files::FolderVisit.with_new_files(@user, [ @folder ])
    end
  end
end
