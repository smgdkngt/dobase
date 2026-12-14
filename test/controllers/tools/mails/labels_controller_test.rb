# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class LabelsControllerTest < ActionDispatch::IntegrationTest
      include ActiveJob::TestHelper

      setup do
        @user = users(:one)
        @other = users(:two)
        @tool = tools(:my_mail)
        @account = mails_accounts(:primary)
        @message = mails_messages(:inbox_read)
        @headers = api_headers(@user, name: "Claude", agent: true)
      end

      test "JSON API creates and removes labels, exposes them on mail show and index, and filters by label" do
        expected_targets = {
          "INBOX" => { "uids" => [ 102 ], "message_ids" => [] },
          "Sent" => { "uids" => [ 104 ], "message_ids" => [] }
        }

        assert_enqueued_jobs 1, only: ImapSyncJob do
          assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [ "Needs_review" ], [] ]) do
            post tool_mail_labels_path(@tool, @message),
              params: { name: "Needs review" },
              headers: @headers, as: :json
          end
        end

        assert_response :created
        created = response.parsed_body
        assert_equal @message.id, created["mail_id"]
        assert_equal @message.thread_key, created["thread_key"]
        assert_equal "Needs review", created["label"]
        assert_equal "Needs_review", created["imap_keyword"]
        assert_equal [ "Needs review" ], created["labels"]
        assert_equal true, created["synced_to_server"]

        # Label with dot in name works on create and destroy
        post tool_mail_labels_path(@tool, @message), params: { name: "v1.0" }, headers: @headers, as: :json
        assert_response :created

        # Mail show JSON includes labels
        get tool_mail_path(@tool, @message), headers: @headers, as: :json
        assert_response :success
        assert_equal [ "Needs review", "v1.0" ], response.parsed_body["labels"]

        # Mail index JSON includes account labels and per-conversation labels
        get tool_mails_path(@tool), headers: @headers, as: :json
        assert_response :success
        body = response.parsed_body
        assert_equal [ "Needs review", "v1.0" ], body["labels"]
        conv = body["conversations"].find { |c| c["thread_id"] == @message.thread_id }
        assert_equal [ "Needs review", "v1.0" ], conv["labels"]

        # Filter by label parameter and inline label: operator
        get tool_mails_path(@tool, label: "Needs review"), headers: @headers, as: :json
        assert_response :success
        assert_equal [ @message.thread_id ], response.parsed_body["conversations"].pluck("thread_id")

        get tool_mails_path(@tool, q: 'label:"Needs review"'), headers: @headers, as: :json
        assert_response :success
        assert_equal [ @message.thread_id ], response.parsed_body["conversations"].pluck("thread_id")

        # DELETE with dot and space in name
        delete tool_mail_label_path(@tool, @message, "v1.0"), headers: @headers, as: :json
        assert_response :no_content

        assert_enqueued_jobs 1, only: ImapSyncJob do
          assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [], [ "Needs_review" ] ]) do
            delete tool_mail_label_path(@tool, @message, "Needs review"), headers: @headers, as: :json
          end
        end
        assert_response :no_content
        assert_empty @message.labels
      end

      test "JSON API returns 422 on invalid, quoted, or reserved label names" do
        post tool_mail_labels_path(@tool, @message), params: { name: "   " }, headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_kind_of Array, response.parsed_body["errors"]

        post tool_mail_labels_path(@tool, @message), params: { name: 'Needs "review"' }, headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_includes response.parsed_body["errors"].join(" "), "cannot contain double quotes"

        post tool_mail_labels_path(@tool, @message), params: { name: "$Opgepakt" }, headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_kind_of Array, response.parsed_body["errors"]
      end

      test "JSON API returns 201 instead of 500 when a duplicate label insert races with RecordNotUnique" do
        @account.labels.create!(thread_key: @message.thread_key, name: "Concurrent")

        post tool_mail_labels_path(@tool, @message), params: { name: "Concurrent" }, headers: @headers, as: :json
        assert_response :created
        assert_equal "Concurrent", response.parsed_body["label"]
      end

      test "read-only token and user without access are forbidden" do
        read_headers = api_headers(@user, permission: "read")

        post tool_mail_labels_path(@tool, @message), params: { name: "Urgent" }, headers: read_headers, as: :json
        assert_response :forbidden

        delete tool_mail_label_path(@tool, @message, "Urgent"), headers: read_headers, as: :json
        assert_response :forbidden

        post tool_mail_labels_path(@tool, @message), params: { name: "Urgent" }, headers: api_headers(@other), as: :json
        assert_response :forbidden
      end

      test "HTML shows label chips in detail and up to two plus overflow in list, plus Labels menu items" do
        sign_in_as @user
        @account.add_label(@message, "Alpha")
        @account.add_label(@message, "Beta")
        @account.add_label(@message, "Gamma")

        get tool_mail_path(@tool, @message)
        assert_response :success

        # Conversation detail shows all 3 clickable label chips
        assert_select ".mail-reading-labels a.mail-label-chip", 3
        assert_select ".mail-reading-labels a[href='#{tool_mails_path(@tool, q: "label:Alpha")}']", text: /Alpha/

        # List row shows at most 2 focusable link chips plus +1, outside the conversation link
        assert_select "#conversation-#{@message.id} a.mail-list-link .mail-label-list-chip", 0
        assert_select "#conversation-#{@message.id} .mail-list-note a.mail-label-list-chip", 2
        assert_select "#conversation-#{@message.id} .mail-list-note a.mail-label-list-chip[href='#{tool_mails_path(@tool, q: "label:Alpha")}']", text: /Alpha/
        assert_select "#conversation-#{@message.id} .mail-list-note .badge", text: "+1"

        # Labels modal uses components/form_field for the new label input
        assert_select "#mail-labels-modal-#{@tool.id} .form-field input[name='name']"

        # ⋯-menu and right-click menu include Labels…
        assert_select ".mail-detail-more template", text: /Labels…/
        assert_select "#conversation-#{@message.id} template", text: /Labels…/
      end

      test "shows local-only notice in labels modal and next to status when server lacks PERMANENTFLAGS wildcard" do
        sign_in_as @user
        @account.update!(supports_keywords: false)

        get tool_mail_path(@tool, @message)
        assert_response :success

        expected = "Labels stay in Dobase: this mail server doesn't keep them."
        assert_select "#mail-labels-modal-#{@tool.id} .mail-labels-local-note", text: expected
        assert_select ".mail-notes-aside .mail-labels-local-note", text: expected
      end

      test "does not show local-only notice when server supports custom keywords" do
        sign_in_as @user
        @account.update!(supports_keywords: true)

        get tool_mail_path(@tool, @message)
        assert_response :success

        assert_select ".mail-labels-local-note", 0
      end

      test "adding and removing labels emits no event" do
        before_count = Event.count

        post tool_mail_labels_path(@tool, @message), params: { name: "Urgent" }, headers: @headers, as: :json
        assert_response :created
        delete tool_mail_label_path(@tool, @message, "Urgent"), headers: @headers, as: :json
        assert_response :no_content

        assert_equal before_count, Event.count
      end
    end
  end
end
