# frozen_string_literal: true

require "test_helper"

module Tools
  class MailsControllerTest < ActionDispatch::IntegrationTest
    include CacheTestHelper

    setup do
      sign_in_as users(:one)
      @tool = tools(:my_mail)
      @account = mails_accounts(:primary)
    end

    test "index renders inbox with messages" do
      get tool_mails_path(@tool)
      assert_response :success
      assert_includes response.body, "Welcome to Dobase"
      assert_includes response.body, "Your weekly report"
    end

    test "the mail page stops refreshing while the server turns the login down" do
      get tool_mails_path(@tool)
      assert_select "[data-mail-refresh-interval-value='60']"

      @account.mark_sync_error!(::Mails::Account::AUTHENTICATION_FAILED)
      get tool_mails_path(@tool)
      assert_select "[data-mail-refresh-interval-value='0']"
      assert_includes response.body, "The mail server didn&#39;t accept the username or password"
    end

    test "a sync that went wrong says so above the list, in words, with a way to try again and to the settings" do
      @account.update!(last_synced_at: Time.zone.parse("2026-11-15 09:41"))
      @account.mark_sync_error!(::Mails::Account::AUTHENTICATION_FAILED)

      travel_to Time.zone.parse("2026-11-15 10:30") do
        get tool_mails_path(@tool)
      end

      assert_select ".sync-problem[role='alert']" do
        assert_select ".sync-problem-text", text: "Not updated since 09:41: the mail server didn't accept the username or password."
        assert_select "a[href='#{tool_sync_path(@tool)}'][data-turbo-method='post']", text: "Try again"
        assert_select "a[href='#{edit_tool_path(@tool, tab: "email")}']", text: "Settings"
      end
    end

    test "one sync that went wrong is no strip yet, an hour of them is" do
      @account.update!(last_synced_at: 10.minutes.ago)
      @account.mark_sync_error!("execution expired")
      get tool_mails_path(@tool)
      assert_select ".sync-problem", count: 0

      travel 55.minutes
      @account.mark_sync_error!("execution expired")
      get tool_mails_path(@tool)
      assert_select ".sync-problem"
    end

    test "a sync that breaks off after the inbox every time gets the strip after an hour, also while the inbox itself syncs" do
      previous, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
      travel_to Time.zone.parse("2026-11-15 09:41")
      sync = ->(broken: true) do
        server = FakeImapServer.new(folders: %w[INBOX Sent])
        server.define_singleton_method(:select) { |folder| broken && folder == "Sent" ? raise(Errno::ECONNRESET) : super(folder) }
        connect_to_imap(server) { SyncEmailsJob.perform_now(@account.id) }
      end
      strip = -> do
        get tool_mails_path(@tool)
        css_select(".sync-problem-text").map(&:text)
      end

      sync.call
      assert_empty strip.call
      travel 55.minutes
      sync.call
      assert_empty strip.call

      travel 10.minutes
      sync.call
      said = [ "Not updated since 09:41: the mail server couldn't be reached. Check the server name, or try again later." ]
      assert_equal said, strip.call
      connect_to_imap(FakeImapServer.new) { SyncInboxJob.perform_now(@account.id) }
      assert_equal said, strip.call

      sync.call(broken: false)
      assert_empty strip.call
      sync.call
      assert_empty strip.call
    ensure
      Rails.cache = previous
    end

    test "the reasons a sync stops are said in words" do
      @account.update!(last_synced_at: 2.hours.ago)
      {
        "Couldn't reach imap.example.com: execution expired" => "the mail server didn't answer in time.",
        "Connection refused - connect(2) for \"imap.example.com\" port 993" => "the mail server refused the connection. Check the server name and port.",
        "imap.example.com could not be found" => "imap.example.com could not be found. Check the server name.",
        "SSL_connect returned=1 errno=0 state=error: certificate verify failed" => "no secure connection could be made. Check the port and the SSL setting.",
        "Something nobody expected" => "the mail server said: Something nobody expected"
      }.each do |error, words|
        @account.mark_sync_error!(error)
        get tool_mails_path(@tool)
        assert_select ".sync-problem-text", text: /: #{Regexp.escape(words)}\z/
      end
    end

    test "an account that never synced says it couldn't" do
      @account.update!(last_synced_at: nil)
      @account.mark_sync_error!("execution expired")

      get tool_mails_path(@tool)

      assert_select ".sync-problem-text", text: "Couldn't get mail: the mail server didn't answer in time."
    end

    test "collaborators see the sync problem but not the settings" do
      @tool.collaborators.create!(user: users(:two), role: "collaborator")
      @account.mark_sync_error!(::Mails::Account::AUTHENTICATION_FAILED)
      sign_in_as users(:two)

      get tool_mails_path(@tool)

      assert_select ".sync-problem" do
        assert_select "a", text: "Try again"
        assert_select "a", text: "Settings", count: 0
      end
      assert_select ".mail-topbar a[href='#{edit_tool_path(@tool, tab: "email")}']", count: 0
    end

    test "a mailbox that syncs has no strip, and its owners reach the settings from its top bar's menu" do
      get tool_mails_path(@tool)

      assert_select ".sync-problem", count: 0
      assert_select ".mail-topbar .tool-topbar-more a[href='#{edit_tool_path(@tool, tab: "email")}']", text: "Mailbox settings"
    end

    test "index with folder=starred shows starred messages" do
      get tool_mails_path(@tool, folder: "starred")
      assert_response :success
      assert_includes response.body, "Important info"
    end

    test "index with folder=trash shows trashed messages" do
      get tool_mails_path(@tool, folder: "trash")
      assert_response :success
      assert_includes response.body, "Old spam"
    end

    test "index with folder=archive shows archived messages" do
      get tool_mails_path(@tool, folder: "archive")
      assert_response :success
      assert_includes response.body, "Archived conversation"
    end

    test "folders show by the names they were given, and are opened and moved to by the server's names" do
      @account.update!(synced_folders: [ "INBOX", "Sent", "B&APw-ro", "Facturen &- bonnen" ].to_json)

      get tool_mail_path(@tool, mails_messages(:inbox_read))

      assert_select "nav.mail-folder-rail a[href=?]", tool_mails_path(@tool, folder: "B&APw-ro"), text: "Büro"
      assert_select "nav.mail-folder-rail a[href=?]", tool_mails_path(@tool, folder: "Facturen &- bonnen"), text: "Facturen & bonnen"
      message = mails_messages(:inbox_read)
      assert_select ".mail-detail-more template" do
        assert_select "a[href=?]", tool_mail_move_path(@tool, message, folder: "B&APw-ro", current_folder: "inbox"), text: "Move to Büro"
        assert_select "a[data-turbo-method=post]", text: "Move to Facturen & bonnen"
      end
      assert_select "#bulk-move-menu button[data-folder=?]", "B&APw-ro", text: "Büro"
      assert_not_includes response.body, ">B&amp;APw-ro<"

      get tool_mails_path(@tool, folder: "B&APw-ro")

      assert_select ".mail-folder-picker button span", text: "Büro"
      assert_includes response.body, "No messages in Büro"
    end

    test "folders the server keeps inside the inbox show by their own names" do
      @account.update!(folder_prefix: "INBOX.", synced_folders: %w[INBOX Sent INBOX.blorpo INBOX.Templates].to_json)

      get tool_mail_path(@tool, mails_messages(:inbox_read))

      assert_select "nav.mail-folder-rail a[href=?]", tool_mails_path(@tool, folder: "INBOX.blorpo"), text: "blorpo"
      assert_select ".mail-detail-more template" do
        assert_select "a[href=?]", tool_mail_move_path(@tool, mails_messages(:inbox_read), folder: "INBOX.Templates", current_folder: "inbox"), text: "Move to Templates"
      end
      assert_select "#bulk-move-menu button[data-folder=?]", "INBOX.blorpo", text: "blorpo"
      assert_not_includes response.body, ">INBOX.blorpo<"

      get tool_mails_path(@tool, folder: "INBOX.blorpo")

      assert_select ".mail-folder-picker button span", text: "blorpo"
      assert_includes response.body, "No messages in blorpo"
    end

    test "a new folder is made where the server keeps its folders, and opened" do
      server = FakeImapServer.new(folders: [ "INBOX" ], capabilities: %w[IMAP4REV1 NAMESPACE], namespace: "INBOX.", delimiter: ".")

      connect_to_imap(server) { post tool_folder_path(@tool), params: { folder_name: "Clients" } }

      assert_equal %w[INBOX.Clients], server.created
      assert_redirected_to tool_mails_path(@tool, folder: "INBOX.Clients")
      assert_equal "Folder \"Clients\" created.", flash[:notice]

      follow_redirect!
      assert_select ".mail-folder-picker button span", text: "Clients"
    end

    test "a new folder gets a plain name" do
      [ "Work (old)", "Receipts*", "Büro", "a" * 101, "" ].each do |name|
        post tool_folder_path(@tool), params: { folder_name: name }

        assert_redirected_to tool_mails_path(@tool)
        assert_equal "Invalid folder name.", flash[:alert], name
      end
    end

    test "index takes the same number of queries however many conversations there are" do
      account = @tool.mail_account
      add_threads = ->(count, offset) do
        count.times do |index|
          account.messages.create!(message_id: "many-#{offset + index}@example.com", folder: "INBOX", subject: "Many #{offset + index}",
            from_address: "many@example.com", sent_at: (offset + index).hours.ago)
        end
      end

      add_threads.call(2, 0)
      few = count_queries { get tool_mails_path(@tool) }
      add_threads.call(20, 2)
      many = count_queries { get tool_mails_path(@tool) }

      assert_response :success
      assert_equal few, many
    end

    test "show renders message detail and marks read" do
      msg = mails_messages(:inbox_unread)
      assert_not msg.read

      get tool_mail_path(@tool, msg)
      assert_response :success
      assert_includes response.body, "Welcome to Dobase"
      assert msg.reload.read
    end

    test "an open message says everyone it went to, by name and address, and a closed one in a line" do
      @account.record_contact("ann@example.com", "Ann Lee")
      many = (1..9).map { |number| "guest#{number}@example.com" }
      received = mails_messages(:inbox_read)
      received.update!(to_addresses: [ "testuser@example.com", "ann@example.com", *many ].to_json, cc_addresses: [ "boss@example.com" ].to_json)
      answer = mails_messages(:sent_message)
      answer.update!(to_addresses: [ "reports@example.com" ].to_json, cc_addresses: [ "ann@example.com" ].to_json, bcc_addresses: [ "boss@example.com" ].to_json)

      get tool_mail_path(@tool, answer)

      # The answer is the last of the conversation, so it is the open one
      assert_select ".mail-recipients:not(.hidden)", count: 1 do
        assert_select "dt", count: 3
        assert_select "dt:nth-of-type(1)", "To"
        assert_select "dd:nth-of-type(1) .mail-recipient", text: /\AReports Bot\s+reports@example\.com\z/
        assert_select "dt:nth-of-type(2)", "Cc"
        assert_select "dd:nth-of-type(2) .mail-recipient", text: /\AAnn Lee\s+ann@example\.com\z/
        assert_select "dt:nth-of-type(3)", "Bcc"
        assert_select "dd:nth-of-type(3) .mail-recipient", text: "boss@example.com"
      end

      # The mail it answers is closed: one line that starts on what it says, and all eleven people ready for when it is opened
      assert_select "[data-collapse-target=preview]:not(.hidden)", count: 1, text: received.snippet
      assert_select ".mail-recipients.hidden[data-collapse-target=content]", count: 1 do
        assert_select "dd:nth-of-type(1) .mail-recipient", count: 11
        assert_select "dd:nth-of-type(1) .mail-recipient", text: /\ATest User\s+testuser@example\.com,\z/
        assert_select "dd:nth-of-type(1) .mail-recipient", text: "guest9@example.com"
        assert_select "dd:nth-of-type(2) .mail-recipient", text: "boss@example.com"
        assert_select "dt", text: "Bcc", count: 0
      end
    end

    test "a mail that is read by opening it is drawn with that change, not as a page that missed one" do
      with_a_cache do
        @tool.announce_change
        before = @tool.change_mark
        get tool_mail_path(@tool, mails_messages(:inbox_unread))

        assert_not_equal before, @tool.change_mark
        assert_select "main[data-presence-drawn-value=?]", @tool.change_mark
      end
    end

    test "a change by someone else while a mail is being opened is one the page missed" do
      with_a_cache do
        @tool.announce_change
        # In a thread, as another request: this one's memory of the cache doesn't know of it
        theirs = nil
        mark_as_read = ::Mails::Message.instance_method(:mark_as_read!)
        tool = @tool
        ::Mails::Message.define_method(:mark_as_read!) do
          theirs ||= Thread.new { tool.mark_change }.value
          mark_as_read.bind_call(self)
        end

        Rails.cache.with_local_cache { get tool_mail_path(@tool, mails_messages(:inbox_unread)) }

        assert theirs
        assert @tool.changed_since?(css_select("main").first["data-presence-drawn-value"])
      ensure
        ::Mails::Message.define_method(:mark_as_read!, mark_as_read)
      end
    end

    test "a conversation opens every message that was unread, and the last one; the others are a line that starts on their text" do
      messages = create_long_conversation

      get tool_mail_path(@tool, messages.last)

      open = messages.values_at(2, 3, 5)
      closed = messages.values_at(0, 1, 4)
      open.each { |message| assert_select "#mail-message-#{message.id}[data-collapse-open-value=true]" }
      closed.each do |message|
        assert_select "#mail-message-#{message.id}[data-collapse-open-value=false]" do
          assert_select "[data-collapse-target=preview]:not(.hidden)", text: message.snippet
          assert_select "[data-collapse-target=content].hidden", minimum: 1
        end
      end
      # Opened is read, and opened again only the last one is open
      assert messages.all? { |message| message.reload.read? }
      get tool_mail_path(@tool, messages.last)
      assert_select "[data-collapse-open-value=true]", count: 1
      # The first one that opened is where the conversation starts reading
      assert_select ".mail-message-in[data-controller~=mail-conversation]"
    end

    test "what a message quotes at its end is folded away behind a button, in HTML and in text" do
      messages = create_long_conversation

      get tool_mail_path(@tool, messages.last)

      # Gmail's quote and Apple Mail's, inside the frame the mail is shown in (which runs no scripts)
      assert_select "#mail-message-#{messages[3].id} iframe[srcdoc*='mail-quote']"
      assert_select "#mail-message-#{messages[5].id} iframe[srcdoc*='mail-quote']"
      # A mail of text only: its "> " lines
      assert_select "#mail-message-#{messages[2].id} .mail-plain-text" do |text|
        assert_includes text.text, "They came back to me"
        assert_select "details.mail-quote:not([open])" do
          assert_select "summary[title='Show the quoted text']"
          assert_select "*", text: /On Monday, Ann Lee wrote:/
        end
      end
    end

    test "a draft and mail that is on its way say who they go to, Bcc included" do
      original = mails_messages(:inbox_read)
      original.update!(thread_id: "lunch-plans")
      draft = mails_messages(:draft_message)
      draft.update!(in_reply_to: original.message_id, thread_id: "lunch-plans", bcc_addresses: [ "boss@example.com" ].to_json)

      get tool_mail_path(@tool, original)

      assert_select ".mail-recipients:not(.hidden)" do
        assert_select "dd:nth-of-type(1) .mail-recipient", text: "recipient@example.com"
        assert_select "dt:nth-of-type(2)", "Bcc"
        assert_select "dd:nth-of-type(2) .mail-recipient", text: "boss@example.com"
      end

      draft.start_sending!
      get tool_mail_path(@tool, draft)

      assert_select "[data-controller~='mail-sending'] .mail-recipients:not(.hidden)" do
        assert_select "dd:nth-of-type(1) .mail-recipient", text: "recipient@example.com"
        assert_select "dd:nth-of-type(2) .mail-recipient", text: "boss@example.com"
      end
    end

    test "a message that names nobody it went to shows no line for them" do
      message = mails_messages(:inbox_unread)
      message.update!(to_addresses: nil)

      get tool_mail_path(@tool, message)

      assert_select ".mail-message-head", count: 1
      assert_select ".mail-recipients", count: 0
    end

    test "show keeps remote content out of an email until the reader asks for it" do
      msg = mails_messages(:inbox_unread)
      msg.update!(body_html: %(<style>body { background: url(https://tracker.example/open.gif) }</style><p>Unique body text</p><img src="https://tracker.example/pixel.gif">))

      get tool_mail_path(@tool, msg)

      assert_includes response.body, "Images are hidden"
      assert_equal 1, response.body.scan("Unique body text").size
      assert_select "[data-email-frame-full-srcdoc-value]", count: 0
      shown = css_select("iframe[data-email-frame-target='frame']").first["srcdoc"]
      assert_includes shown, %(content="default-src 'none'; img-src data: cid: http://www.example.com/tools/#{@tool.id}/file_downloads/;)
      assert_not_includes shown, "https://tracker.example/pixel.gif"
      assert_not_includes response.body, "https://tracker.example/pixel.gif"

      images_url = css_select("[data-email-frame-images-url-value]").first["data-email-frame-images-url-value"]
      assert_equal tool_mail_body_path(@tool, msg, fold_quote: 1), images_url
      get images_url, as: :json
      assert_response :success
      on_request = response.parsed_body["srcdoc"]
      assert_not_includes on_request, "Content-Security-Policy"
      assert_includes on_request, "https://tracker.example/pixel.gif"
    end

    test "show leaves out the text of scripts and the title" do
      msg = mails_messages(:inbox_unread)
      msg.update!(body_html: %(<html><head><title>Notification</title></head><body><p>Hi</p><script type="application/ld+json">{"@context": "http://schema.org"}</script></body></html>))

      get tool_mail_path(@tool, msg)

      shown = css_select("iframe[data-email-frame-target='frame']").first["srcdoc"]
      assert_includes shown, "<p>Hi</p>"
      assert_not_includes shown, "schema.org"
      assert_not_includes shown, "Notification"
    end

    test "show keeps text that reads like an event handler, and no event handlers" do
      msg = mails_messages(:inbox_unread)
      msg.update!(body_html: %(<p>Totaal onkosten = 45,00 euro</p><p>De <b>online = "ja"</b> optie</p><p onclick="alert(1)">Hi</p><img src="https://example.com/a.png" onerror=alert(2) onload='alert(3)'>))

      get tool_mail_path(@tool, msg)

      frame = css_select("iframe[data-email-frame-target='frame']").first
      get frame.parent.parent["data-email-frame-images-url-value"], as: :json
      assert_response :success
      [ frame["srcdoc"], response.parsed_body["srcdoc"] ].each do |shown|
        assert_includes shown, "<p>Totaal onkosten = 45,00 euro</p>"
        assert_includes shown, %(<b>online = "ja"</b>)
        assert_not_includes shown, "alert"
        assert_empty Nokogiri::HTML5(shown).css("*").flat_map { |element| element.attribute_nodes.map(&:name) }.grep(/\Aon/i)
      end
    end

    test "show puts the pictures a message carries in its text, and lists only the other attachments" do
      msg = mails_messages(:inbox_unread)
      msg.update!(body_html: %(<p>Look</p><img src="cid:logo@example.com">))
      logo = msg.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
      logo.file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")
      report = msg.attachments.create!(filename: "report.pdf", content_type: "application/pdf", file_size: 3)
      report.file.attach(io: StringIO.new("PDF"), filename: "report.pdf", content_type: "application/pdf")

      get tool_mail_path(@tool, msg)

      shown = css_select("iframe[data-email-frame-target='frame']").first["srcdoc"]
      assert_includes shown, %(src="#{tool_file_download_path(@tool, logo.file.attachment)}")
      assert_not_includes response.body, Base64.strict_encode64("PNG"), "the picture is linked, never put in the page"
      assert_includes response.body, "1 attachment"
      assert_includes response.body, "report.pdf"
      assert_not_includes response.body, "logo.png"
      assert_select "button span[title='1 attachment'] svg[aria-label='1 attachment']", 1, "a paperclip in the message's header"
    end

    test "show leaves the paperclip out of the header of a message without attachments" do
      get tool_mail_path(@tool, mails_messages(:inbox_unread))

      assert_select "button span[title$='attachment']", 0
    end

    test "show offers to load images when only CSS pulls in remote content" do
      msg = mails_messages(:inbox_unread)
      msg.update!(body_html: %(<style>body { background: url('https://tracker.example/open.gif') }</style><p>Hi</p>))

      get tool_mail_path(@tool, msg)

      assert_includes response.body, "Images are hidden"
    end

    test "the list says how many messages it has" do
      get tool_mails_path(@tool, folder: "trash")
      assert_select "span", text: "1 message"

      get tool_mails_path(@tool)
      assert_select "span", text: "3 messages"
    end

    test "the compose form is titled after what it's for" do
      message = mails_messages(:inbox_read)
      {
        new_tool_mail_path(@tool) => "New Message",
        new_tool_mail_path(@tool, reply_to: message.id) => "Reply",
        new_tool_mail_path(@tool, reply_to: message.id, reply_all: true) => "Reply All",
        new_tool_mail_path(@tool, forward: message.id) => "Forward",
        new_tool_mail_path(@tool, draft_id: mails_messages(:draft_message).id) => "Edit Draft"
      }.each do |path, heading|
        get path

        assert_select "h1", heading
        assert_select "title", "#{heading} - My Mail - #{Rails.application.config.x.app.name}"
      end
    end

    test "new mail, a reply and a forward start with the account's signature under an empty line" do
      @account.update!(signature: "Ann Lee\nAcme & Sons <sales>")
      message = mails_messages(:inbox_read)
      expected = "<p></p><p>Ann Lee<br>Acme &amp; Sons &lt;sales&gt;</p>"

      [ new_tool_mail_path(@tool), new_tool_mail_path(@tool, reply_to: message.id), new_tool_mail_path(@tool, forward: message.id) ].each do |path|
        get path

        assert_select "input[type=hidden][name=body][value=?]", expected
      end
    end

    test "a draft that is opened again doesn't get the signature a second time" do
      @account.update!(signature: "Ann Lee")
      draft = mails_messages(:draft_message)
      draft.update!(body_html: "<p>Hello</p><p>Ann Lee</p>")

      get new_tool_mail_path(@tool, draft_id: draft.id)

      assert_select "input[type=hidden][name=body][value=?]", "<p>Hello</p><p>Ann Lee</p>"
    end

    test "a reply that continues its draft doesn't get the signature a second time" do
      @account.update!(signature: "Ann Lee")
      original = mails_messages(:inbox_read)
      mails_messages(:draft_message).update!(in_reply_to: original.message_id, body_html: "<p>Half a reply</p>")

      get new_tool_mail_path(@tool, reply_to: original.id)

      assert_select "input[type=hidden][name=body][value=?]", "<p>Half a reply</p>"
    end

    test "without a signature new mail starts empty" do
      @account.update!(signature: "  ")

      get new_tool_mail_path(@tool)

      assert_select "input[type=hidden][name=body][value=?]", ""
    end

    test "the compose form sits next to the folder it was started from, which doesn't refresh under it" do
      message = mails_messages(:inbox_read)
      get new_tool_mail_path(@tool, reply_to: message.id, folder: "inbox")

      assert_select ".mail-layout.mail-detail-open[data-mail-refresh-interval-value='0']"
      assert_select ".mail-list-item.selected", text: /#{message.subject}/
      assert_select "turbo-frame.mail-content form[action='#{tool_mails_path(@tool)}']"
    end

    test "show redirects drafts to the compose form" do
      draft = mails_messages(:draft_message)
      get tool_mail_path(@tool, draft)
      assert_redirected_to new_tool_mail_path(@tool, draft_id: draft.id)
    end

    test "show redirects drafts to the compose form keeping the folder" do
      draft = mails_messages(:draft_message)
      get tool_mail_path(@tool, draft, folder: "drafts")
      assert_redirected_to new_tool_mail_path(@tool, draft_id: draft.id, folder: "drafts")
    end

    test "show offers to add a pending invite to the user's writable calendars" do
      msg = mails_messages(:inbox_unread)
      invite = msg.calendar_invites.create!(uid: "planning@example.com", method: "REQUEST", summary: "Quarterly planning",
                                            starts_at: Time.utc(2026, 10, 1, 9), ends_at: Time.utc(2026, 10, 1, 10))
      calendars_accounts(:icloud_account).calendars.create!(name: "Holidays", remote_id: "/holidays/", read_only: true)
      calendars_accounts(:pending_account).calendars.create!(name: "Theirs", remote_id: "/theirs/")

      get tool_mail_path(@tool, msg)

      assert_response :success
      assert_select "h4", text: "Quarterly planning"
      assert_select "form[action=?] input[name=invite_id][value=?]", tool_calendar_invites_path(tools(:my_calendar)), invite.id.to_s
      assert_equal [ "My Calendar - Personal", "My Calendar - Work" ], css_select("select[name=calendar_id] option").map(&:text)
    end

    test "which calendar an invitation went to shows only to who can open that calendar" do
      calendar, starts_at = calendars_calendars(:personal), Time.utc(2026, 10, 1, 9)
      event = calendar.events.create!(uid: "standup@example.com", summary: "Standup", starts_at: starts_at, ends_at: starts_at + 1.hour)
      invitation = { uid: event.uid, summary: "Standup", starts_at: starts_at, ends_at: starts_at + 1.hour }
      accepted, cancelled = mails_messages(:inbox_read), mails_messages(:inbox_unread)
      invite = accepted.calendar_invites.create!(**invitation, method: "REQUEST", status: "accepted", added_to_calendar: calendar, created_event: event)
      cancelled.calendar_invites.create!(**invitation, method: "CANCEL", status: "cancelled")
      @tool.collaborators.find_or_create_by!(user: users(:two)) { |collaborator| collaborator.role = "collaborator" }

      assert_equal calendar, invite.calendar_for(users(:one))
      assert_nil invite.calendar_for(users(:two))

      sign_in_as users(:two)
      get tool_mail_path(@tool, accepted)
      assert_response :success
      assert_select ".badge", text: "Accepted"
      assert_select ".invite-added", count: 0

      get tool_mail_path(@tool, cancelled)
      assert_includes response.body, "This event has been cancelled."
      assert_select "a", text: /View in Calendar/, count: 0
      assert_not_includes response.body, tool_calendar_path(tools(:my_calendar))
    end

    test "show marks a cancelled invitation and points to the event still in the calendar" do
      calendar = calendars_calendars(:personal)
      starts_at = Time.utc(2026, 10, 1, 9)
      event = calendar.events.create!(uid: "standup@example.com", summary: "Standup", starts_at: starts_at, ends_at: starts_at + 1.hour)
      mails_messages(:inbox_read).calendar_invites.create!(uid: "standup@example.com", method: "REQUEST", status: "accepted", summary: "Standup",
                                                           starts_at: starts_at, ends_at: starts_at + 1.hour, added_to_calendar: calendar, created_event: event)
      msg = mails_messages(:inbox_unread)
      msg.calendar_invites.create!(uid: "standup@example.com", method: "CANCEL", status: "cancelled", summary: "Standup",
                                   starts_at: starts_at, ends_at: starts_at + 1.hour)

      get tool_mail_path(@tool, msg)

      assert_response :success
      assert_includes response.body, "This event has been cancelled."
      assert_select "a[href=?]", tool_calendar_path(tools(:my_calendar), week_start: starts_at.to_date), text: /View in Calendar/
      assert_select "input[name=invite_id]", count: 0
    end

    test "show leaves out replies to the user's own invitations" do
      msg = mails_messages(:inbox_unread)
      msg.calendar_invites.create!(uid: "planning@example.com", method: "REPLY", summary: "Quarterly planning",
                                   starts_at: Time.utc(2026, 10, 1, 9), ends_at: Time.utc(2026, 10, 1, 10))

      get tool_mail_path(@tool, msg)

      assert_response :success
      assert_select "h3", text: "Calendar Invitation", count: 0
    end

    test "show says where an accepted invite went, and links to its event" do
      msg = mails_messages(:inbox_unread)
      msg.calendar_invites.create!(uid: "planning@example.com", method: "REQUEST", summary: "Quarterly planning", status: "accepted",
                                   starts_at: Time.utc(2026, 10, 1, 9), ends_at: Time.utc(2026, 10, 1, 10),
                                   added_to_calendar: calendars_calendars(:personal), created_event: calendars_events(:meeting))

      get tool_mail_path(@tool, msg)

      assert_select ".invite-added", text: /In\s+Personal: Thu 1 Oct( 2026)?, 09:00/
      assert_select "a[href=?]", tool_calendar_event_path(tools(:my_calendar), calendars_events(:meeting)), text: "Open in Calendar"
      assert_select "select[name=calendar_id]", count: 0
    end

    test "show gives an all-day invite its own dates, west of UTC too" do
      users(:one).update!(timezone: "Pacific Time (US & Canada)")
      msg = mails_messages(:inbox_unread)
      msg.calendar_invites.create!(uid: "offsite@example.com", method: "REQUEST", summary: "Offsite", status: "accepted", all_day: true,
                                   starts_at: Time.utc(2026, 10, 1), ends_at: Time.utc(2026, 10, 3),
                                   added_to_calendar: calendars_calendars(:personal), created_event: calendars_events(:meeting))

      get tool_mail_path(@tool, msg)

      assert_select "p", text: /Thursday 1 October 2026\s+– Friday 2 October 2026/
      assert_not_includes response.body, "September 30"
      assert_not_includes response.body, "30 September"
      assert_select ".invite-added", text: /Thu 1 Oct( 2026)?, all day/
    end

    test "show still renders a message whose invite has no title or times" do
      msg = mails_messages(:inbox_unread)
      msg.calendar_invites.create!(uid: "untimed@example.com", method: "REQUEST", summary: "")

      get tool_mail_path(@tool, msg)

      assert_response :success
      assert_select "h4", text: "(No title)"
    end

    test "create with nobody in To, Cc or Bcc sends nothing and shows the compose form again" do
      assert_no_enqueued_jobs only: SendMailJob do
        assert_no_difference -> { @account.messages.count } do
          post tool_mails_path(@tool), params: { to: "", cc: " ", bcc: "", subject: "Hi", body: "<p>Hi</p>" }
        end
      end

      assert_response :unprocessable_entity
      assert_includes response.body, "Add a recipient: To, Cc or Bcc is empty."
    end

    test "create from a draft with nobody to send it to leaves the draft a draft" do
      draft = mails_messages(:draft_message)
      post tool_mails_path(@tool), params: { to: "", subject: "Hi", body: "<p>Hi</p>", draft_id: draft.id }

      assert_response :unprocessable_entity
      assert draft.reload.draft?
      assert_not draft.sending?
    end

    test "create with Bcc only is sent" do
      assert_enqueued_jobs 1, only: SendMailJob do
        post tool_mails_path(@tool), params: { to: "", bcc: "friend@example.com", subject: "Hi", body: "<p>Hi</p>" }
      end
      assert_response :redirect
    end

    test "create with an invalid address shows the compose form again" do
      post tool_mails_path(@tool), params: { to: "not-an-address", subject: "Hi", body: "<p>Hi</p>" }
      assert_response :unprocessable_entity
      assert_includes response.body, "Invalid email address: not-an-address"
    end

    test "create sends to recipients written with their name" do
      deliveries = capture_smtp_deliveries_in_the_background do
        post tool_mails_path(@tool), params: {
          to: "Friendly Sender <sender@example.com>", cc: "Reports Bot <reports@example.com>, boss@example.com", subject: "Hello", body: "<p>Hi</p>"
        }
      end

      assert_redirected_to tool_mail_path(@tool, @account.messages.sent.find_by!(subject: "Hello"), folder: "inbox")
      assert_equal [ "sender@example.com", "reports@example.com", "boss@example.com" ], deliveries.sole[:recipients]
      assert_match "To: Friendly Sender <sender@example.com>", deliveries.sole[:message]
    end

    test "create refuses a name without a valid address" do
      [ "Friendly Sender <sender>", "Friendly Sender <sender@example.com" ].each do |recipient|
        post tool_mails_path(@tool), params: { to: recipient, subject: "Hi", body: "<p>Hi</p>" }

        assert_response :unprocessable_entity
        assert_includes response.body, "Invalid email address: #{ERB::Util.html_escape(recipient)}"
      end
    end

    test "a reply goes out in the conversation it answers" do
      original = mails_messages(:inbox_read)
      original.update!(references: "<msg-000@example.com>")

      get new_tool_mail_path(@tool, reply_to: original.id)
      assert_select "input[name=in_reply_to][value=?]", original.message_id

      deliveries = capture_smtp_deliveries_in_the_background do
        post tool_mails_path(@tool), params: {
          to: "reports@example.com", subject: "Re: Your weekly report", body: "<p>Thanks</p>", in_reply_to: original.message_id
        }
      end

      reply = @account.messages.sent.find_by!(subject: "Re: Your weekly report")
      assert_redirected_to tool_mail_path(@tool, original, folder: "inbox")
      assert_match "In-Reply-To: <msg-002@example.com>", deliveries.sole[:message]
      assert_match(/References: <msg-000@example.com>\s+<msg-002@example.com>/, deliveries.sole[:message])
      assert_equal original.message_id, reply.in_reply_to
      assert_includes original.conversation, reply
    end

    test "a reply that can't be sent is still a reply when the form comes back" do
      original = mails_messages(:inbox_read)

      post tool_mails_path(@tool), params: {
        to: "not-an-address", subject: "Re: Your weekly report", body: "<p>Thanks</p>", in_reply_to: original.message_id
      }

      assert_response :unprocessable_entity
      assert_select "input[name=in_reply_to][value=?]", original.message_id
      assert_select "h1", "Reply"
    end

    test "index with search query filters messages" do
      get tool_mails_path(@tool, q: "Welcome")
      assert_response :success
      assert_includes response.body, "Welcome to Dobase"
    end

    test "index redirects to account setup when no account" do
      tool_no_mail = Tool.create!(name: "Empty Mail", tool_type: tool_types(:mail), owner: users(:one))
      get tool_mails_path(tool_no_mail)
      assert_redirected_to new_tool_mails_account_path(tool_no_mail)

      get new_tool_mail_path(tool_no_mail)
      assert_redirected_to new_tool_mails_account_path(tool_no_mail)
    end

    test "collaborators see that the owner hasn't connected a mail account yet" do
      tool = Tool.create!(name: "Team Mail", tool_type: tool_types(:mail), owner: users(:one))
      # First in this collaborator's own sidebar, so the dashboard lands on it.
      tool.collaborators.create!(user: users(:two), role: "collaborator").update!(sidebar_position: -1)
      sign_in_as users(:two)
      # As a phone gets it; for a wide window the dashboard goes to the workspace
      cookies[:workspace] = "off"

      get root_path
      3.times { follow_redirect! if response.redirect? }

      assert_response :success
      assert_equal tool_mails_path(tool), path
      assert_select "h1", "Team Mail"
      assert_select "div", text: "The owner of Team Mail hasn't connected a mail account yet. Once they have, the mail shows up here."

      get new_tool_mail_path(tool)
      assert_response :success
      assert_select "div", text: /hasn't connected a mail account yet/
    end

    test "a draft reply shows as not sent in its conversation, and replying continues it" do
      original = mails_messages(:inbox_read)
      draft = mails_messages(:draft_message)
      original.update!(thread_id: "lunch-plans")
      draft.update!(in_reply_to: original.message_id, thread_id: "lunch-plans")

      get tool_mail_path(@tool, original)

      assert_select ".badge", text: "Draft"
      assert_select ".mail-draft-note", text: /Not sent yet/
      assert_select ".mail-draft-note a[href=?]", new_tool_mail_path(@tool, draft_id: draft.id, folder: "inbox")
      assert_select "a[href=?]", new_tool_mail_path(@tool, reply_to: original.id, folder: "inbox"), text: /Continue your reply/
    end

    test "a draft in the trash is out of its conversation, and opens there as mail that isn't written on" do
      original = mails_messages(:inbox_read)
      draft = mails_messages(:draft_message)
      original.update!(thread_id: "lunch-plans")
      draft.update!(in_reply_to: original.message_id, thread_id: "lunch-plans")
      draft.move_to_trash!

      get tool_mail_path(@tool, original)

      assert_select ".badge", text: "Draft", count: 0
      assert_select "a[href=?]", new_tool_mail_path(@tool, reply_to: original.id, folder: "inbox"), text: /Reply…/

      get tool_mail_path(@tool, draft, folder: "trash")

      assert_response :success
      assert_select ".badge", text: "Draft"
      assert_select ".mail-draft-note", count: 0
      assert_select ".mail-list-item a[href=?]", tool_mail_path(@tool, draft, folder: "trash")
    end

    test "a draft discarded in its conversation leaves the conversation open" do
      original = mails_messages(:inbox_read)
      draft = mails_messages(:draft_message)
      original.update!(thread_id: "lunch-plans")
      draft.update!(in_reply_to: original.message_id, thread_id: "lunch-plans")

      delete tool_mail_path(@tool, draft, from: "conversation", folder: "inbox")

      assert_redirected_to tool_mail_path(@tool, original, folder: "inbox")
      assert_not ::Mails::Message.exists?(draft.id)
    end

    test "destroy from inbox trashes message" do
      msg = mails_messages(:inbox_read)
      delete tool_mail_path(@tool, msg)
      assert msg.reload.trashed
    end

    test "destroy from trash permanently deletes message" do
      msg = mails_messages(:trashed_message)
      assert_difference "::Mails::Message.count", -1 do
        delete tool_mail_path(@tool, msg)
      end
    end

    test "requires authentication" do
      sign_out
      get tool_mails_path(@tool)
      assert_redirected_to new_session_path
    end

    test "create forwards attachments from this account only" do
      own_attachment = attachment_on(mails_messages(:inbox_read), "report.pdf")
      foreign_attachment = attachment_on(mails_messages(:other_inbox), "agenda.pdf")

      deliveries = capture_sent_mail do
        post tool_mails_path(@tool), params: {
          to: "friend@example.com", subject: "Fwd: files", body: "<p>See attached</p>",
          forward_attachment_ids: [ own_attachment.id, foreign_attachment.id ]
        }
      end

      assert_redirected_to tool_mail_path(@tool, @account.messages.sent.find_by!(subject: "Fwd: files"), folder: "inbox")
      assert_equal 1, deliveries.size
      assert_equal [ own_attachment.file.blob ], deliveries.first[:attachments]
    end

    test "sent mail has a text part with the paragraphs of its HTML" do
      deliveries = capture_sent_mail do
        post tool_mails_path(@tool), params: { to: "friend@example.com", subject: "Plans", body: "<p>Hi,</p><p>Thursday works.</p>" }
      end

      assert_equal "<p>Hi,</p><p>Thursday works.</p>", deliveries.first[:body_html]
      assert_equal "Hi,\n\nThursday works.", deliveries.first[:body]
    end

    test "a reply from the compose page quotes the original below the editor, not in it" do
      original = mails_messages(:inbox_read)
      original.update!(from_name: "Ann <Lee>", body_html: "<p>Lunch?</p>")

      get new_tool_mail_path(@tool, reply_to: original.id)

      assert_equal "", css_select("input[type=hidden][name=body]").first["value"]
      assert_select "input[type=hidden][name=quoted_message_id][value=?]", original.id.to_s
      assert_includes quote_frame, "<p>On #{original.sent_at.strftime('%a, %b %-d, %Y at %-I:%M %p')}, Ann &lt;Lee&gt; &lt;#{original.from_address}&gt; wrote:</p>" +
        %(<blockquote type="cite"><p>Lunch?</p></blockquote>)
      # Nobody changed the quote: the mail goes along as it was written
      assert_select "input[name=quote_html]", count: 0
      assert_select "details.compose-quote:not([open])"
    end

    test "the quote of a reply shows its pictures, and says what each goes out as" do
      original = mails_messages(:inbox_read)
      original.update!(body_html: %(<p>Lunch?</p><img src="cid:logo@example.com"><img src="https://example.com/pixel.png" alt="Pixel">))
      logo = original.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
      logo.file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")

      get new_tool_mail_path(@tool, reply_to: original.id)

      assert_includes quote_frame, %(<img src="data:image/png;base64,#{Base64.strict_encode64('PNG')}" data-src="cid:quote-#{logo.id}@dobase">)
      # Nothing is loaded from outside the mail until its sender's images are wanted
      assert_includes quote_frame, %(<img alt="Pixel" data-src="https://example.com/pixel.png">)
      assert_includes quote_frame, "Content-Security-Policy"

      @account.trusted_senders.create!(email_address: original.from_address)
      get new_tool_mail_path(@tool, reply_to: original.id)

      assert_includes quote_frame, %(<img src="https://example.com/pixel.png" alt="Pixel">)
      assert_not_includes quote_frame, "Content-Security-Policy"
    end

    test "a reply goes out with its quote as it was changed, and only the pictures left in it" do
      original = mails_messages(:inbox_read)
      original.update!(body_html: %(<p>Lunch?</p><p>The password is hunter2</p><img src="cid:logo@example.com"><img src="cid:chart@example.com">))
      logo, chart = %w[logo chart].map do |name|
        original.attachments.create!(filename: "#{name}.png", content_type: "image/png", file_size: 3, content_id: "#{name}@example.com").tap do |picture|
          picture.file.attach(io: StringIO.new("PNG"), filename: "#{name}.png", content_type: "image/png")
        end
      end

      deliveries = capture_smtp_deliveries_in_the_background do
        post tool_mails_path(@tool), params: {
          to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id,
          quote_html: %(<p>Ann wrote:</p><blockquote type="cite"><p onclick="alert(1)">Lunch?</p><script>alert(2)</script><img src="cid:quote-#{logo.id}@dobase"></blockquote>)
        }
      end

      sent = Mail.new(deliveries.sole[:message])
      assert_match %r{<p[^>]*>Sure</p><p[^>]*>Ann wrote:</p><blockquote[^>]*><p[^>]*>Lunch\?</p><img src="cid:quote-#{logo.id}@dobase"></blockquote>\z}, sent.html_part.decoded
      assert_no_match(/hunter2|alert|quote-#{chart.id}/, deliveries.sole[:message])
      assert_equal [ "<quote-#{logo.id}@dobase>" ], sent.attachments.map(&:content_id)
      assert_equal "Sure\n\nAnn wrote:\n\n> Lunch?", sent.text_part.decoded

      copy = @account.messages.sent.find_by!(subject: "Re: Lunch")
      assert_no_match "hunter2", copy.body_html
      assert_equal [ nil, nil ], copy.values_at(:quoted_message_id, :quote_html)
    end

    test "a draft keeps its quote as it was changed, and the compose page opens with it" do
      original = mails_messages(:inbox_read)
      original.update!(body_html: "<p>Lunch?</p><p>The password is hunter2</p>")
      server = FakeImapServer.new(folders: [ "INBOX", "Drafts" ])

      connect_to_imap(server) do
        perform_enqueued_jobs(only: SyncDraftJob) do
          post tool_mail_drafts_path(@tool), params: {
            to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id,
            quote_html: %(<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>)
          }
        end
      end

      draft = @account.messages.drafts.find_by!(subject: "Re: Lunch")
      assert_equal %(<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>), draft.quote_html
      # Other mail programs show the draft as it will go out
      assert_no_match "hunter2", server.appended_messages.sole[:message]
      assert_match "Ann wrote:", server.appended_messages.sole[:message]

      get new_tool_mail_path(@tool, draft_id: draft.id)
      assert_includes quote_frame, %(<body><p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote></body>)
      assert_select "details.compose-quote[open] input[type=hidden][name=quote_html][value=?]", draft.quote_html

      # Saved again as the form has it, and sent from there
      patch tool_mail_draft_path(@tool, draft), params: { subject: "Re: Lunch", body: "<p>Sure!</p>", quoted_message_id: original.id, quote_html: draft.quote_html }
      assert_equal %(<p>Sure!</p><p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>), draft.reload.outgoing_html

      # Quoted anew, the mail is there as it was written
      patch tool_mail_draft_path(@tool, draft), params: { quoted_message_id: original.id }
      assert_nil draft.reload.quote_html
      assert_match "hunter2", draft.outgoing_html
    end

    test "a send that is refused comes back with the quote as it was changed" do
      original = mails_messages(:inbox_read)
      original.update!(body_html: "<p>Lunch?</p><p>The password is hunter2</p>")

      post tool_mails_path(@tool), params: {
        to: "not an address", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id,
        quote_html: %(<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>)
      }

      assert_response :unprocessable_entity
      assert_includes quote_frame, %(<body><p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote></body>)
      assert_select "input[type=hidden][name=quote_html][value=?]", %(<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>)
      assert_no_match "hunter2", response.body
    end

    test "a reply goes out with the mail it answers quoted as it is, and its pictures" do
      original = mails_messages(:inbox_read)
      original.update!(body_html: %(<table style="background: url('https://example.com/bg.png')"><tr><td><img src="cid:logo@example.com">Ann</td></tr></table>))
      logo = original.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
      logo.file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")

      deliveries = capture_smtp_deliveries_in_the_background do
        post tool_mails_path(@tool), params: {
          to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id
        }
      end

      sent = Mail.new(deliveries.sole[:message])
      html = sent.html_part.decoded
      assert_match %r{<p[^>]*>Sure</p><p[^>]*>On .*wrote:</p><blockquote}, html
      assert_includes html, %(background: url('https://example.com/bg.png'))
      assert_includes html, %(src="cid:quote-#{logo.id}@dobase")
      picture = sent.attachments.sole
      assert_equal [ "logo.png", "<quote-#{logo.id}@dobase>", "PNG" ], [ picture.filename, picture.content_id, picture.decoded ]
      assert_match "> Ann", sent.text_part.decoded

      copy = @account.messages.sent.find_by!(subject: "Re: Lunch")
      assert_includes copy.body_html, "wrote:"
      assert_equal [ "quote-#{logo.id}@dobase" ], copy.attachments.map(&:content_id)
    end

    # A job runs in the time zone it was queued in (ActiveJob), which is the sender's

    test "a reply says when the mail it answers was sent in the sender's time zone, as the compose page did" do
      users(:one).update!(timezone: "Amsterdam")
      original = mails_messages(:inbox_read)
      original.update!(sent_at: Time.utc(2026, 9, 29, 8, 23))

      get new_tool_mail_path(@tool, reply_to: original.id)
      assert_includes quote_frame, "On Tue, Sep 29, 2026 at 10:23 AM, Reports Bot"

      deliveries = capture_smtp_deliveries_in_the_background do
        post tool_mails_path(@tool), params: {
          to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id
        }
      end

      sent = Mail.new(deliveries.sole[:message])
      assert_includes sent.html_part.decoded, "On Tue, Sep 29, 2026 at 10:23 AM, Reports Bot"
      assert_includes sent.text_part.decoded, "On Tue, Sep 29, 2026 at 10:23 AM, Reports Bot"
      assert_includes @account.messages.sent.find_by!(subject: "Re: Lunch").body_html, "On Tue, Sep 29, 2026 at 10:23 AM, Reports Bot"
    end

    test "a draft on the server says when the mail it answers was sent in the time zone of whoever saved it" do
      users(:one).update!(timezone: "Amsterdam")
      original = mails_messages(:inbox_read)
      original.update!(sent_at: Time.utc(2026, 9, 29, 8, 23))
      server = FakeImapServer.new(folders: [ "INBOX", "Drafts" ])

      connect_to_imap(server) do
        perform_enqueued_jobs(only: SyncDraftJob) do
          post tool_mail_drafts_path(@tool), params: { to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id }
        end
      end

      assert_includes Mail.new(server.appended_messages.sole[:message]).html_part.decoded, "On Tue, Sep 29, 2026 at 10:23 AM, Reports Bot"
    end

    test "mail that couldn't be sent is a draft on the server with its quote in the sender's time zone" do
      users(:one).update!(timezone: "Amsterdam")
      original = mails_messages(:inbox_read)
      original.update!(sent_at: Time.utc(2026, 9, 29, 8, 23))
      server = FakeImapServer.new(folders: [ "INBOX", "Drafts" ])
      smtp = SmtpTestHelper::FakeSmtp.new
      smtp.define_singleton_method(:start) { |*| raise SocketError, "getaddrinfo: Temporary failure in name resolution" }
      SmtpSendService.singleton_class.define_method(:new) { |*args| super(*args).tap { |service| service.define_singleton_method(:build_smtp) { smtp } } }

      connect_to_imap(server) do
        perform_enqueued_jobs(only: [ SendMailJob, SyncDraftJob ]) do
          post tool_mails_path(@tool), params: { to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id }
        end
      end

      assert_includes Mail.new(server.appended_messages.sole[:message]).html_part.decoded, "On Tue, Sep 29, 2026 at 10:23 AM, Reports Bot"
    ensure
      SmtpSendService.singleton_class.remove_method(:new)
    end

    test "a draft keeps the mail it quotes, and without it goes out without a quote" do
      original = mails_messages(:inbox_read)

      post tool_mail_drafts_path(@tool), params: { to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id }
      draft = @account.messages.drafts.find_by!(subject: "Re: Lunch")
      assert_equal original, draft.quoted_message

      get new_tool_mail_path(@tool, draft_id: draft.id)
      assert_select "input[type=hidden][name=quoted_message_id][value=?]", original.id.to_s

      patch tool_mail_draft_path(@tool, draft), params: { quoted_message_id: "" }
      assert_nil draft.reload.quoted_message
      assert_equal "<p>Sure</p>", draft.outgoing_html
    end

    test "a reply that quotes nothing shows the mail it answers, to read and not to send" do
      original = mails_messages(:inbox_unread)
      original.update!(body_html: %(<p>The door code is 4711.</p><img src="https://tracker.example/pixel.png">))
      post tool_mail_drafts_path(@tool), params: { to: "sender@example.com", subject: "Re: Welcome", body: "<p>Thanks</p>", in_reply_to: original.message_id }
      draft = @account.messages.drafts.find_by!(subject: "Re: Welcome")
      assert_nil draft.quoted_message

      get new_tool_mail_path(@tool, draft_id: draft.id)

      assert_select "form.compose details.compose-answered:not([open])", count: 1 do
        assert_select "summary", text: /In reply to Friendly Sender/
        assert_select "summary .badge", text: "Not sent along"
        assert_select "iframe[srcdoc*=?]", "The door code is 4711."
        # Its pictures stay out until asked for, and nothing in it is a field or a form of its own
        assert_select "iframe[srcdoc*=?]", "tracker.example", count: 0
        assert_select "button[type=button]", text: "Show images"
        assert_select "input, textarea, select, form", count: 0
      end
      assert_select "input[name=quoted_message_id]", count: 0
      assert_select ".compose-quote", count: 0

      post tool_mails_path(@tool), params: { draft_id: draft.id, to: "sender@example.com", subject: "Re: Welcome", body: "<p>Thanks</p>", in_reply_to: original.message_id }
      deliveries = capture_smtp_deliveries { perform_enqueued_jobs(only: SendMailJob) }

      assert_match "In-Reply-To: <msg-001@example.com>", deliveries.sole[:message]
      assert_no_match "door code", deliveries.sole[:message]
    end

    test "a reply that quotes the mail it answers shows the quote, and a new message neither" do
      get new_tool_mail_path(@tool, reply_to: mails_messages(:inbox_unread).id)
      assert_select ".compose-quote", count: 1
      assert_select ".compose-answered", count: 0

      get new_tool_mail_path(@tool)
      assert_select ".compose-quote, .compose-answered", count: 0
    end

    test "a draft sent elsewhere while its form was open isn't sent again from that form" do
      draft = mails_messages(:draft_message)
      get new_tool_mail_path(@tool, draft_id: draft.id)
      assert_select "[data-compose-target=gone][hidden]"
      assert_select "form[data-compose-draft-url-value=?]", tool_mail_path(@tool, draft, format: :json)
      # Sent from the CLI in the meantime
      draft.destroy!

      assert_no_enqueued_jobs(only: SendMailJob) do
        post tool_mails_path(@tool), params: { draft_id: draft.id, to: "friend@example.com", subject: "Plans", body: "<p>Hi</p>" }
      end

      assert_response :unprocessable_entity
      assert_select ".flash-alert", text: "This draft was already sent or deleted elsewhere, so it wasn't sent again. Send it once more to send it as new mail."
      # The text is still there, now as new mail: sending it once more is a choice made knowingly
      assert_select "input[name=subject][value=Plans]"
      assert_select "input[name=draft_id]", count: 0
      assert_not ::Mails::Message.exists?(subject: "Plans")
    end

    test "mail sent off has left Drafts and opens as sent mail, marked until it has gone out in the background" do
      draft = mails_messages(:draft_message)
      draft.update!(uid: 9)

      post tool_mails_path(@tool), params: { draft_id: draft.id, folder: "drafts", to: "friend@example.com", bcc: "me@example.com", subject: "Plans", body: "<p>Hi</p>" }

      assert_redirected_to tool_mail_path(@tool, draft, folder: "drafts")
      assert_enqueued_with(job: SendMailJob, args: [ draft, users(:one), { sending: draft.reload.message_id } ])
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "delete_draft", 9, "Drafts", "<draft-001@local>" ])
      assert_equal [ [ "friend@example.com" ], [ "me@example.com" ], "Plans" ], [ draft.reload.to_addresses_list, draft.bcc_addresses_list, draft.subject ]
      assert_equal [ "Sent", false, true, nil ], draft.values_at(:folder, :draft, :sending, :uid)

      follow_redirect!
      assert_select "h1", "Plans"
      assert_select "[data-controller~='mail-sending'] .badge", text: "Sending…"
      assert_select "#conversation-#{draft.id}", count: 0
      assert_select ".mail-draft-note", count: 0

      deliveries = capture_smtp_deliveries { perform_enqueued_jobs(only: SendMailJob) }

      assert_equal [ "friend@example.com", "me@example.com" ], deliveries.sole[:recipients]
      assert_equal [ "Sent", false, false ], draft.reload.values_at(:folder, :draft, :sending)
      assert_equal draft.message_id, Mail.new(deliveries.sole[:message]).message_id
      assert_equal draft, @account.messages.sent.find_by!(subject: "Plans")

      get tool_mail_path(@tool, draft, folder: "drafts")
      assert_select "[data-controller~='mail-sending']", count: 0
    end

    test "a reply sent off shows in the conversation it answers, opened as the folder's list opens it" do
      original = mails_messages(:inbox_read)

      post tool_mails_path(@tool), params: {
        folder: "inbox", to: "reports@example.com", subject: "Re: Your weekly report", body: "<p>Thanks for these</p>", in_reply_to: original.message_id
      }

      # On the mail in the inbox, so archiving the conversation leaves the reply in Sent
      assert_redirected_to tool_mail_path(@tool, original, folder: "inbox")
      follow_redirect!
      assert_select "#conversation-#{original.id}.selected"
      assert_select "h1", "Your weekly report"
      assert_select "[data-controller~='mail-sending']", count: 1
      assert_includes response.body, "Thanks for these"

      post tool_mail_archive_path(@tool, original, folder: "inbox")
      reply = @account.messages.sent.find_by!(subject: "Re: Your weekly report")
      assert_equal [ true, false ], [ original.reload.archived?, reply.archived? ]
    end

    test "a reply to mail of your own goes to the people it went to" do
      sent = mails_messages(:sent_message)
      sent.update!(to_addresses: [ "ann@example.com" ].to_json, cc_addresses: [ "bob@example.com", @account.email_address ].to_json)

      get new_tool_mail_path(@tool, reply_to: sent.id)
      assert_select "input[name=to][value=?]", "ann@example.com"
      assert_select "input[name=cc][value=?]", ""

      get new_tool_mail_path(@tool, reply_to: sent.id, reply_all: true)
      assert_select "input[name=to][value=?]", "ann@example.com"
      assert_select "input[name=cc][value=?]", "bob@example.com"
    end

    test "a reply to all leaves out what was saved as an address of a group's name" do
      original = mails_messages(:inbox_read)
      original.update!(to_addresses: [ "undisclosed-recipients@", "@" ].to_json, cc_addresses: [ "bob@example.com" ].to_json)

      get new_tool_mail_path(@tool, reply_to: original.id, reply_all: true)

      # (with the name the account knows them by, which the field shows)
      assert_select "input[name=to][value=?]", "Reports Bot <reports@example.com>"
      assert_select "input[name=cc][value=?]", "bob@example.com"
    end

    test "the people of a mail being written are tokens under the names the account knows" do
      @account.record_contact("ann@example.com", "Lee, Ann")

      get new_tool_mail_path(@tool, to: "ann@example.com, sender@example.com, stranger@example.com, nobody")

      assert_select "[data-recipients-field-value=to] ul li[data-address]", 4
      assert_select "li[data-address='ann@example.com'][data-name='Lee, Ann'] button[title='ann@example.com']", text: /Lee, Ann/
      assert_select "li[data-address='sender@example.com'][data-name='Friendly Sender']"
      assert_select "li[data-address='stranger@example.com']:not([data-invalid])", text: /stranger@example.com/
      assert_select "li[data-address='nobody'][data-invalid]", text: /not a valid address/
      assert_select "input[name=to][value=?]", '"Lee, Ann" <ann@example.com>, Friendly Sender <sender@example.com>, stranger@example.com, nobody'
    end

    test "a mail is kept by its addresses, and a name it was written with is remembered" do
      post tool_mail_drafts_path(@tool), params: { to: '"Lee, Ann" <ann@example.com>; joe@example.com', cc: "Friendly <sender@example.com>", subject: "Names" }

      draft = @account.messages.drafts.find_by!(subject: "Names")
      assert_equal [ "ann@example.com", "joe@example.com" ], draft.to_addresses_list
      assert_equal [ "sender@example.com" ], draft.cc_addresses_list
      assert_equal "Lee, Ann", @account.contacts.find_by!(email_address: "ann@example.com").name
      assert_equal 0, @account.contacts.find_by!(email_address: "ann@example.com").times_contacted
    end

    test "mail goes out to people under their names" do
      @account.record_contact("ann@example.com", "Ann Lee")

      deliveries = capture_smtp_deliveries do
        perform_enqueued_jobs(only: SendMailJob) do
          post tool_mails_path(@tool), params: { to: "ann@example.com, Joe Bloggs <joe@example.com>", cc: "sender@example.com", subject: "Named", body: "<p>Hi</p>" }
        end
      end

      mail = Mail.new(deliveries.sole[:message])
      assert_equal "Ann Lee <ann@example.com>, Joe Bloggs <joe@example.com>", mail[:to].decoded
      assert_equal "Friendly Sender <sender@example.com>", mail[:cc].decoded
      assert_equal [ "ann@example.com", "joe@example.com", "sender@example.com" ], deliveries.sole[:recipients]
      assert_equal [ "ann@example.com", "joe@example.com" ], @account.messages.sent.find_by!(subject: "Named").to_addresses_list
    end

    test "the list of an address field has the people written to most and latest first" do
      write_to "anders@example.com", times: 3, days_ago: 300
      write_to "ann@example.com", times: 2, days_ago: 2
      @account.record_contact("ann@example.com", "Ann Lee")
      @account.contacts.create!(email_address: "joanna@example.com", name: "Joanna Park")

      get tool_mails_contacts_path(@tool, q: "an"), headers: { "Turbo-Frame" => "recipient-options-1-to" }

      assert_response :success
      assert_select "turbo-frame#recipient-options-1-to [role=option]", 3
      assert_equal [ "ann@example.com", "anders@example.com", "joanna@example.com" ], css_select("[role=option]").map { |option| option["data-address"] }
      assert_select "[role=option][data-address='ann@example.com'][data-name='Ann Lee'] b", text: "An"
    end

    test "mail that can't be sent stays a draft, with its attachments, and the sender hears why" do
      attachment = attachment_on(mails_messages(:inbox_read), "report.pdf")
      SmtpSendService.alias_method :send_email_without_failure, :send_email
      SmtpSendService.define_method(:send_email) { |**| raise SmtpSendService::SendError, "Error: certificate verify failed" }

      perform_enqueued_jobs(only: SendMailJob) do
        post tool_mails_path(@tool), params: {
          to: "friend@example.com", subject: "Plans", body: "<p>Hi</p>", forward_attachment_ids: [ attachment.id ],
          attachments: [ fixture_file_upload("sample.png", "image/png") ]
        }
      end

      draft = @account.messages.drafts.find_by!(subject: "Plans")
      assert_equal [ "report.pdf", "sample.png" ], draft.attachments.map(&:filename).sort
      assert_enqueued_with(job: SyncDraftJob, args: [ draft.id ])

      notification = users(:one).notifications.order(:created_at).last
      assert_equal "MailNotSentNotifier", notification.event.type
      assert_equal "Couldn't send “Plans”, it's in your drafts: Error: certificate verify failed", notification.message
      assert_equal new_tool_mail_path(@tool, draft_id: draft.id), notification.url
    ensure
      SmtpSendService.alias_method :send_email, :send_email_without_failure
      SmtpSendService.remove_method :send_email_without_failure
    end

    test "a draft with forwarded attachments sends them along from the compose page" do
      draft = mails_messages(:draft_message)
      attachment = attachment_on(draft, "report.pdf")

      get new_tool_mail_path(@tool, draft_id: draft.id)

      assert_response :success
      assert_select "input[type=hidden][name='forward_attachment_ids[]'][value=?]", attachment.id.to_s
      assert_select ".mail-attachment", text: /report\.pdf/
      assert_select "button[data-action='click->compose#removeCarried'][data-on-draft][aria-label='Remove report.pdf']"
    end

    test "a forward's files each have a remove button, and one taken off doesn't go along" do
      original = mails_messages(:inbox_read)
      keep = attachment_on(original, "keep.pdf")
      attachment_on(original, "drop.pdf")

      get new_tool_mail_path(@tool, forward: original.id)
      assert_select "button[aria-label='Remove drop.pdf']:not([data-on-draft])"

      # The form as it is sent with the one taken off
      post tool_mail_drafts_path(@tool), params: { to: "friend@example.com", subject: "Fwd: Files", body: "<p>FYI</p>", forward_attachment_ids: [ keep.id ] }
      assert_equal [ "keep.pdf" ], @account.messages.drafts.find_by!(subject: "Fwd: Files").attachments.map(&:filename)
    end

    test "a file taken off a saved draft is removed from it when the draft is saved or sent" do
      draft = mails_messages(:draft_message)
      keep = attachment_on(draft, "keep.pdf")
      drop = attachment_on(draft, "drop.pdf")

      patch tool_mail_draft_path(@tool, draft), params: { subject: draft.subject, remove_attachment_ids: [ drop.id ] }
      assert_equal [ "keep.pdf" ], draft.reload.attachments.map(&:filename)
      assert draft.has_attachments

      patch tool_mail_draft_path(@tool, draft), params: { subject: draft.subject, remove_attachment_ids: [ keep.id ] }
      assert_empty draft.reload.attachments
      assert_not draft.has_attachments
    end

    test "a file taken off a draft that is sent from the compose page doesn't go out" do
      draft = mails_messages(:draft_message)
      keep = attachment_on(draft, "keep.pdf")
      drop = attachment_on(draft, "drop.pdf")

      post tool_mails_path(@tool), params: {
        draft_id: draft.id, to: "friend@example.com", subject: "Plans", body: "<p>Hi</p>",
        forward_attachment_ids: [ keep.id ], remove_attachment_ids: [ drop.id ]
      }

      assert_equal [ "keep.pdf" ], draft.reload.attachments.map(&:filename)
      assert_not ::Mails::Attachment.exists?(drop.id)
    end

    test "an own folder shows how much unread mail is in it" do
      @account.update!(synced_folders: %w[INBOX Sent Receipts Clients].to_json)
      mails_messages(:inbox_unread).update!(folder: "Receipts")
      mails_messages(:inbox_read).update!(folder: "Clients")

      get tool_mails_path(@tool)

      assert_select ".mail-folder-rail a[href*='folder=Receipts'] .badge", text: "1"
      assert_select ".mail-folder-rail a[href*='folder=Clients'] .badge", count: 0

      get tool_mails_path(@tool), headers: api_headers(users(:one), permission: "read")

      assert_equal({ "Receipts" => 1 }, response.parsed_body["counts"]["folders"])
    end

    test "an open message from a list offers a quiet way out of it" do
      message = mails_messages(:inbox_read)
      message.update!(list_unsubscribe: "<mailto:leave@lists.example?subject=stop>, <https://lists.example/leave?id=7>")

      get tool_mail_path(@tool, message)

      assert_select "a.mail-unsubscribe-link[href='https://lists.example/leave?id=7'][rel~=noopener]", text: "Unsubscribe"

      message.update!(list_unsubscribe: "<mailto:leave@lists.example?subject=stop>")
      get tool_mail_path(@tool, message)

      assert_select "a.mail-unsubscribe-link[href*='to=leave%40lists.example'][href*='subject=stop']", text: "Unsubscribe"
    end

    test "mail in the junk folder offers no way out, which would confirm the address to its sender" do
      @account.update!(synced_folders: %w[INBOX Sent Junk].to_json)
      message = mails_messages(:inbox_read)
      message.update!(folder: "Junk", list_unsubscribe: "<https://lists.example/leave?id=7>")

      get tool_mail_path(@tool, message)

      assert_response :success
      assert_select ".mail-unsubscribe", count: 0
    end

    test "a message with no way out, or only an unsafe one, offers none" do
      message = mails_messages(:inbox_read)
      message.update!(list_unsubscribe: "<javascript:alert(1)>, <http://lists.example/leave>")

      get tool_mail_path(@tool, message)

      assert_select ".mail-unsubscribe", count: 0
    end

    private

    # Mail in Sent, as another mail program would have left it there
    def write_to(address, times:, days_ago:)
      times.times do |time|
        @account.messages.create!(message_id: "<to-#{address}-#{time}@example.com>", folder: "Sent", subject: "Note", read: true,
          from_address: @account.email_address, to_addresses: [ address ].to_json, sent_at: (days_ago + time).days.ago, thread_id: "to-#{address}-#{time}")
      end
    end

    def attachment_on(message, filename)
      message.attachments.create!(filename: filename, content_type: "application/pdf", file_size: 6).tap do |attachment|
        attachment.file.attach(io: StringIO.new("%PDF-1"), filename: filename, content_type: "application/pdf")
      end
    end

    # The compose page sends mail with SendMailJob
    # The page the compose form shows the quoted mail as, in its frame
    def quote_frame
      css_select(".compose-quote iframe").sole["srcdoc"]
    end

    def capture_smtp_deliveries_in_the_background(&block)
      capture_smtp_deliveries { perform_enqueued_jobs(only: SendMailJob, &block) }
    end

    # Records what would have been sent instead of talking to an SMTP server.
    def capture_sent_mail
      deliveries = []
      SmtpSendService.alias_method :send_email_without_capture, :send_email
      SmtpSendService.define_method(:send_email) { |**options| deliveries << options }
      perform_enqueued_jobs(only: SendMailJob) { yield }
      deliveries
    ensure
      SmtpSendService.alias_method :send_email, :send_email_without_capture
      SmtpSendService.remove_method :send_email_without_capture
    end
  end
end
