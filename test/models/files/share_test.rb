# frozen_string_literal: true

require "test_helper"

module Files
  class ShareTest < ActiveSupport::TestCase
    setup { @file = file_items(:readme) }

    test "a share set to expire on a day lasts until the end of that day" do
      travel_to Time.zone.local(2030, 9, 16, 9) do
        share = @file.create_share!(created_by: users(:one), expires_at: "2030-09-17")

        assert_equal Time.zone.local(2030, 9, 17).end_of_day.to_fs(:db), share.expires_at.to_fs(:db)
        assert share.active?
      end

      travel_to Time.zone.local(2030, 9, 17, 23, 30) { assert_not @file.share.reload.expired? }
      travel_to Time.zone.local(2030, 9, 18, 0, 30) { assert @file.share.reload.expired? }
    end

    test "an exact expiry time is kept as it is" do
      share = @file.create_share!(created_by: users(:one), expires_at: Time.zone.local(2030, 1, 15, 12))

      assert_equal Time.zone.local(2030, 1, 15, 12), share.expires_at
    end

    test "update_settings changes and clears expiry and password" do
      share = @file.create_share!(created_by: users(:one), expires_at: "2030-01-10", password: "old-password")

      assert share.update_settings(expires_at: "2030-05-20", password: "", remove_password: false, expires_at_present: true)
      assert_equal Date.new(2030, 5, 20), share.reload.expires_at.to_date
      assert share.authenticate("old-password")

      assert share.update_settings(expires_at: "", password: "new-password", remove_password: false, expires_at_present: true)
      assert_nil share.reload.expires_at
      assert share.authenticate("new-password")
      assert_not share.authenticate("old-password")

      assert share.update_settings(expires_at: nil, password: "", remove_password: "1", expires_at_present: false)
      assert_not share.reload.password_protected?
    end

    test "update_settings refuses an unreadable expires_at and keeps the existing expiry" do
      share = @file.create_share!(created_by: users(:one), expires_at: "2030-01-10")

      %w[not-a-date 2030-02-31 2030-99-99].each do |bad_date|
        assert_not share.update_settings(expires_at: bad_date, expires_at_present: true), "Expected #{bad_date.inspect} to fail validation"
        assert_includes share.errors[:expires_at], I18n.t("errors.messages.invalid")
        assert_equal Date.new(2030, 1, 10), share.reload.expires_at.to_date
      end
    end

    test "create refuses an unreadable expires_at" do
      share = @file.build_share(created_by: users(:one), expires_at: "not-a-date")

      assert_not share.valid?
      assert_includes share.errors[:expires_at], I18n.t("errors.messages.invalid")
    end

    test "frame_id is scoped per shareable" do
      folder = file_folders(:documents)

      assert_equal "share-content-file-#{@file.id}", Files::Share.frame_id(@file)
      assert_equal "share-content-folder-#{folder.id}", Files::Share.frame_id(folder)
    end
  end
end
