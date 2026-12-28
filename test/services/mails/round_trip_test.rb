# frozen_string_literal: true

require "test_helper"

# What is done to mail here, made on the server afterwards, and what the next syncs make of it
class Mails::RoundTripTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  # A server that keeps the mail it is given: folders is { name => { uid => raw message } }
  class Server < FakeImapServer
    attr_accessor :uid_validities

    def initialize(folders:, uid_validities: {})
      super(folders: folders.keys, uid_validities: uid_validities,
        messages: folders.flat_map { |folder, mail| mail.map { |uid, raw| [ [ folder, uid ], raw ] } }.to_h)
      @last_uid = 1000
    end

    def subjects_in(folder)
      @messages.filter_map { |(name, _), raw| Mail.new(raw).subject if name == folder }.sort
    end

    def add(folder, raw, uid: @last_uid += 1) = @messages[[ folder, uid ]] = raw
    def take(folder, uid) = @messages.delete([ folder, uid ])

    def uid_copy(uids, folder)
      Array(uids).each { |uid| (raw = @messages[[ @selected.last, uid ]]) && add(folder, raw) }
    end

    def uid_expunge(uids) = Array(uids).each { |uid| take(@selected.last, uid) }
    def append(folder, message, _flags, _date = nil) = add(folder, message)

    # In the order of the folder, not of the question
    def uid_fetch(uids, attrs) = super(Array(uids).sort, attrs)

    # A header is searched for a part of it
    def uid_search(criteria)
      here = @messages.select { |(folder, _), _| folder == @selected.last }
      here = here.select { |_, raw| "<#{Mail.new(raw).message_id}>".include?(criteria.last) } if criteria.first == "HEADER"
      here.keys.map(&:last).sort
    end
  end

  setup do
    @account = mails_accounts(:primary)
    @account.messages.destroy_all
    @account.update!(archive_folder: "Archive")
  end

  test "mail trashed right after it was put back from the archive goes to the server's trash" do
    on_server("INBOX" => { 5 => raw("coffee") }) do |server|
      sync
      message = @account.messages.sole
      @account.archive([ message ])
      @account.unarchive([ message ])
      @account.trash([ message.reload ])
      make_changes

      assert_equal [ [], [ "coffee" ] ], [ server.subjects_in("INBOX"), server.subjects_in("Trash") ]
      travel 16.minutes
      sync
      assert_equal [ [ "Trash", "coffee" ] ], here
    end
  end

  test "mail trashed while it was missing from a folder numbered anew goes to the server's trash" do
    on_server("INBOX" => { 5 => raw("coffee") }, uid_validities: { "INBOX" => 1 }) do |server|
      sync
      server.uid_validities = { "INBOX" => 2 }
      mail = server.take("INBOX", 5)
      sync
      message = @account.messages.sole
      assert message.missing_since
      server.add("INBOX", mail, uid: 1)

      @account.trash([ message ])
      make_changes

      assert_equal [ [], [ "coffee" ] ], [ server.subjects_in("INBOX"), server.subjects_in("Trash") ]
      travel 16.minutes
      sync
      assert_equal [ [ "Trash", "coffee" ] ], here
    end
  end

  test "two mails with one Message-ID both stay in the trash, here and on the server" do
    on_server("INBOX" => { 5 => raw("new", id: "fixed") }, "Trash" => { 9 => raw("old", id: "fixed") }) do |server|
      sync
      @account.trash([ @account.messages.find_by!(folder: "INBOX") ])
      # The inbox still has it until the change is made there
      sync
      assert_equal [ %w[Trash new], %w[Trash old] ], here

      make_changes
      3.times do
        sync
        assert_equal [ %w[Trash new], %w[Trash old] ], here
      end
      assert_equal %w[new old], server.subjects_in("Trash")
      assert_equal({ "old" => 9, "new" => 1001 }, @account.messages.pluck(:subject, :uid).to_h)
    end
  end

  test "of two mails with one Message-ID only the one that is put back leaves the trash" do
    [ false, true ].each do |synced_between|
      on_server("INBOX" => { 5 => raw("new", id: "fixed") }, "Trash" => { 9 => raw("old", id: "fixed") }) do |server|
        sync
        undo = Mails::Undo.record(@account, :put_back, [ @account.messages.find_by!(folder: "INBOX") ], user: users(:one)) { @account.trash(_1) }
        make_changes
        sync if synced_between
        Mails::Undo.find(undo.token, account: @account, user: users(:one)).apply
        make_changes

        assert_equal [ [ "new" ], [ "old" ] ], [ server.subjects_in("INBOX"), server.subjects_in("Trash") ]
        2.times do
          sync
          assert_equal [ %w[INBOX new], %w[Trash old] ], here
          assert @account.messages.all?(&:uid)
        end
      end
      @account.messages.destroy_all
    end
  end

  test "deleting one of two mails with one Message-ID for good leaves the other on the server" do
    on_server("INBOX" => { 5 => raw("new", id: "fixed") }, "Trash" => { 9 => raw("old", id: "fixed") }) do |server|
      sync
      message = @account.messages.find_by!(folder: "INBOX")
      @account.trash([ message ])
      make_changes
      @account.delete_for_good([ message ])
      make_changes

      assert_equal [ "old" ], server.subjects_in("Trash")
    end
  end

  test "two mails with one Message-ID in one folder are two mails" do
    on_server("INBOX" => { 5 => raw("first", id: "fixed"), 6 => raw("second", id: "fixed") }) do
      2.times do
        sync
        assert_equal [ %w[INBOX first], %w[INBOX second] ], here
      end
      assert_equal({ "first" => 5, "second" => 6 }, @account.messages.pluck(:subject, :uid).to_h)
    end
  end

  test "mail with the Message-ID of mail that is here is mail of its own, and the other stays what it was" do
    [ [ 5, 6 ], [ 6, 5 ] ].each do |first_uid, second_uid|
      on_server("INBOX" => { first_uid => raw("first", id: "fixed") }) do |server|
        sync
        first = @account.messages.sole
        before = first.attributes.except("updated_at")

        server.add("INBOX", raw("second", id: "fixed", file: "second.txt"), uid: second_uid)
        last_event = Event.maximum(:id).to_i
        3.times do
          sync
          assert_equal before, first.reload.attributes.except("updated_at")
          assert_empty first.attachments
          assert_equal [ %w[INBOX first], %w[INBOX second] ], here
        end
        second = @account.messages.find_by!(subject: "second")
        assert_equal [ second_uid, second.id_of_its_own, [ "second.txt" ] ], [ second.uid, second.message_id, second.attachments.pluck(:filename) ]
        # A lower number than the folder had is old mail, as ever
        received = second_uid > first_uid ? [ [ "mail.received", second.id ] ] : []
        assert_equal received, Event.where(id: last_event + 1..).pluck(:kind, :record_id)
      end
      @account.messages.destroy_all
    end
  end

  test "mail with the Message-ID of mail in another folder is received" do
    on_server("Archive" => { 5 => raw("first", id: "fixed") }) do |server|
      sync
      server.add("INBOX", raw("second", id: "fixed"), uid: 6)
      last_event = Event.maximum(:id).to_i
      2.times { sync }

      assert_equal [ %w[Archive first], %w[INBOX second] ], here
      assert_equal [ [ "mail.received", @account.messages.find_by!(folder: "INBOX").id ] ], Event.where(id: last_event + 1..).pluck(:kind, :record_id)
    end
  end

  test "mail on its way back to its folder keeps its place when another with its Message-ID comes in" do
    on_server("INBOX" => { 5 => raw("first", id: "fixed") }) do |server|
      sync
      first = @account.messages.sole
      @account.archive([ first ])
      make_changes
      @account.unarchive([ first ])
      server.add("INBOX", raw("second", id: "fixed"), uid: 900)
      sync
      assert_equal [ "first", nil ], first.reload.values_at(:subject, :uid)

      make_changes
      2.times { sync }
      assert_equal %w[first second], server.subjects_in("INBOX")
      assert_equal [ "fixed@example.com", "first" ], first.reload.values_at(:message_id, :subject)
      assert_equal({ "first" => 1002, "second" => 900 }, @account.messages.where(folder: "INBOX").pluck(:subject, :uid).to_h)
    end
  end

  test "of two archived mails with one Message-ID the one that is put back comes back" do
    %w[first second].each do |wanted|
      on_server("INBOX" => { 5 => raw("first", id: "fixed"), 6 => raw("second", id: "fixed") }) do |server|
        sync
        @account.archive(@account.messages.order(uid: :desc).to_a)
        make_changes
        sync
        @account.unarchive([ @account.messages.find_by!(folder: "INBOX", subject: wanted) ])
        make_changes

        assert_equal [ wanted ], server.subjects_in("INBOX")
      end
      @account.messages.destroy_all
    end
  end

  test "two mails with one Message-ID each get their own number when the folder is numbered anew" do
    on_server("INBOX" => { 5 => raw("first", id: "fixed"), 6 => raw("second", id: "fixed") }, uid_validities: { "INBOX" => 1 }) do |server|
      sync
      kept = @account.messages.pluck(:subject, :id).to_h
      mails = [ 5, 6 ].map { |uid| server.take("INBOX", uid) }
      server.uid_validities = { "INBOX" => 2 }
      mails.each_with_index { |mail, index| server.add("INBOX", mail, uid: 2 - index) }

      2.times do
        sync
        assert_equal({ "first" => 2, "second" => 1 }, @account.messages.pluck(:subject, :uid).to_h)
        assert_equal kept, @account.messages.pluck(:subject, :id).to_h
      end
    end
  end

  test "a mail the folder has twice is one mail here, that keeps its number" do
    mail = raw("twice")
    on_server("INBOX" => { 5 => mail, 6 => mail }) do
      3.times do
        sync
        assert_equal [ [ "twice", 5 ] ], @account.messages.pluck(:subject, :uid)
      end
    end
  end

  test "a draft thrown away after the drafts folder was numbered anew leaves it on the server too" do
    [ [ "Trash" ], [] ].each do |trash|
      server = Server.new(folders: [ "INBOX", "Drafts", "Archive", *trash ].index_with({}), uid_validities: { "Drafts" => 1 })
      connect_to_imap(server) do
        ImapSyncService.new(@account).sync_folders
        draft, other = %w[Plan Other].map { |subject| @account.new_draft(subject: subject, body_html: "<p>x</p>", to_addresses: "[]").tap(&:save!) }
        [ draft, other ].each { |each| SyncDraftJob.perform_now(each.id) }
        server.uid_validities = { "Drafts" => 2 }

        @account.trash([ draft.reload ])
        make_changes

        assert_equal [ "Other" ], server.subjects_in("Drafts")
        assert_equal trash.map { "Plan" }, server.subjects_in("Trash")
      end
    end
  end

  test "an account that goes to another mailbox gets that one's mail, also when its folders are numbered alike" do
    first, second = %w[old other].map { |name| (1..60).to_h { |uid| [ uid, raw("#{name} #{uid}") ] } }
    on_server("INBOX" => first, uid_validities: { "INBOX" => 1 }) { sync }
    # Asked for before the change, and made after it
    @account.set_read([ @account.messages.find_by!(uid: 2) ], true)
    @account.update!(username: "other@example.com", password: "typed-again")

    on_server("INBOX" => second, uid_validities: { "INBOX" => 1 }) do |server|
      @account.set_read([ @account.messages.find_by!(uid: 3) ], true)
      make_changes
      assert_empty server.stored, "a number from the other mailbox was used in this one"

      sync
      assert_equal 60, @account.messages.where("subject LIKE 'other %'").where.not(uid: nil).count
      assert_empty @account.messages.where("subject LIKE 'old %'").where.not(uid: nil)
    end
  end

  test "mail whose subject was read otherwise when it came in is still the same mail, wherever it goes" do
    ways = {
      ->(mail) { @account.trash([ mail ]) } => "Trash",
      ->(mail) { @account.move([ mail ], "Receipts") } => "Receipts",
      ->(mail) { @account.archive([ mail ]); settle; @account.trash([ mail.reload ]) } => "Trash",
      ->(mail) { @account.archive([ mail ]); settle; @account.unarchive([ mail.reload ]) } => "INBOX",
      ->(mail) { @account.trash([ mail ]); settle; @account.restore([ mail.reload ]) } => "INBOX"
    }
    ways.each_with_index do |(way, folder), index|
      @account.messages.destroy_all
      on_server("INBOX" => { 5 => raw("Café", id: "old-#{index}") }, "Receipts" => {}) do |server|
        sync
        mail = @account.messages.sole
        mail.update_columns(subject: "Caf\uFFFD\uFFFD", created_at: 90.days.ago)

        way.call(mail)
        2.times { settle }

        assert_equal [ [ folder, "Café" ] ], here
        assert_equal [ folder ], %w[INBOX Archive Trash Receipts].select { |name| server.subjects_in(name).any? }
      end
    end
  end

  test "mail that is trashed without a number leaves another with its Message-ID that came in since" do
    on_server("INBOX" => { 5 => raw("first", id: "fixed") }) do |server|
      sync
      first = @account.messages.sole
      @account.archive([ first ])
      make_changes
      @account.unarchive([ first.reload ])
      make_changes
      @account.trash([ first.reload ])
      server.append("INBOX", raw("second", id: "fixed"), [])
      sync
      make_changes

      assert_equal [ [ "second" ], [ "first" ] ], [ server.subjects_in("INBOX"), server.subjects_in("Trash") ]
    end
  end

  test "deleting mail for good leaves another with its Message-ID that is still to be put back" do
    on_server("INBOX" => { 5 => raw("first", id: "fixed"), 6 => raw("second", id: "fixed") }) do |server|
      sync
      first, second = %w[first second].map { |subject| @account.messages.find_by!(subject: subject) }
      @account.trash([ first, second ])
      make_changes
      @account.restore([ second.reload ])
      put_back = enqueued_jobs.dup
      enqueued_jobs.clear
      @account.delete_for_good([ first.reload ])
      make_changes

      assert_includes server.subjects_in("Trash"), "second"
      enqueued_jobs.concat(put_back)
    end
  end

  private
    def settle
      make_changes
      sync
    end

    def on_server(uid_validities: {}, **folders)
      server = Server.new(folders: { "INBOX" => {}, "Sent" => {}, "Archive" => {}, "Trash" => {} }.merge(folders), uid_validities: uid_validities)
      connect_to_imap(server) { yield server }
    end

    def raw(subject, id: subject.tr(" ", "-"), file: nil)
      mail = Mail.new(from: "ann@example.com", to: "me@example.com", subject: subject, message_id: "<#{id}@example.com>", date: Time.current, body: "About #{subject}")
      mail.add_file(filename: file, content: "content") if file
      mail.to_s
    end

    def sync
      SyncEmailsJob.new.perform(@account.id)
      @account.reload
    end

    def make_changes = perform_enqueued_jobs(only: ImapSyncJob)
    def here = @account.messages.order(:folder, :subject).pluck(:folder, :subject)
end
