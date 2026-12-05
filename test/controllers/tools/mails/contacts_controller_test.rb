# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class ContactsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @account = mails_accounts(:primary)
        @anna = @account.contacts.create!(email_address: "anna@example.com", name: "Anna", times_contacted: 3)
        @bob = @account.contacts.create!(email_address: "bob@example.com")
      end

      test "the mail tool's settings list the remembered contacts" do
        get edit_tool_path(@tool, tab: "contacts")

        assert_response :success
        assert_select "[data-tab='contacts'] input[name='mails_contact[name]'][value='Anna']"
        assert_select "[data-tab='contacts']", text: /bob@example\.com/
      end

      test "a contact's name is changed from the settings" do
        patch tool_mails_contact_path(@tool, @anna), params: { mails_contact: { name: "  Anna de Vries " } }

        assert_redirected_to edit_tool_path(@tool, tab: "contacts")
        assert_equal "Anna de Vries", @anna.reload.name
      end

      test "an empty name is no name" do
        patch tool_mails_contact_path(@tool, @anna), params: { mails_contact: { name: "" } }

        assert_nil @anna.reload.name
      end

      test "a contact is removed from the settings" do
        delete tool_mails_contact_path(@tool, @anna)

        assert_redirected_to edit_tool_path(@tool, tab: "contacts")
        assert_not ::Mails::Contact.exists?(@anna.id)
      end

      test "the API lists every contact without a query, and still finds people with one" do
        get tool_mails_contacts_path(@tool), headers: api_headers(users(:one), permission: "read")

        assert_response :success
        assert_equal %w[anna@example.com bob@example.com], response.parsed_body.map { |contact| contact["email_address"] }
        assert_equal @anna.id, response.parsed_body.first["id"]

        get tool_mails_contacts_path(@tool, q: "anna"), headers: api_headers(users(:one), permission: "read")

        assert_includes response.parsed_body.map { |contact| contact["email_address"] }, "anna@example.com"
      end

      test "a token changes and removes a contact" do
        headers = api_headers(users(:one))

        patch tool_mails_contact_path(@tool, @anna), params: { name: "Anna V." }, headers: headers, as: :json
        assert_response :success
        assert_equal "Anna V.", response.parsed_body["name"]

        delete tool_mails_contact_path(@tool, @bob), headers: headers
        assert_response :no_content
        assert_not ::Mails::Contact.exists?(@bob.id)
      end

      test "a read token can't change a contact" do
        patch tool_mails_contact_path(@tool, @anna), params: { name: "Other" }, headers: api_headers(users(:one), permission: "read"), as: :json

        assert_response :forbidden
        assert_equal "Anna", @anna.reload.name
      end

      test "someone without the tool can't see or change its contacts" do
        sign_in_as users(:two)

        patch tool_mails_contact_path(@tool, @anna), params: { mails_contact: { name: "Other" } }
        delete tool_mails_contact_path(@tool, @bob)

        assert_equal "Anna", @anna.reload.name
        assert ::Mails::Contact.exists?(@bob.id)
      end

      test "a contact of another mailbox isn't found" do
        other = Tool.create!(name: "Other mail", tool_type: tool_types(:mail), owner: users(:one))
        account = other.create_mail_account!(email_address: "other@example.com", username: "other@example.com", password: "secret",
          imap_host: "imap.example.com", smtp_host: "smtp.example.com")
        stranger = account.contacts.create!(email_address: "stranger@example.com", name: "Stranger")

        patch tool_mails_contact_path(@tool, stranger), params: { name: "Other" }, headers: api_headers(users(:one)), as: :json

        assert_response :not_found
        assert_equal "Stranger", stranger.reload.name
      end
    end
  end
end
