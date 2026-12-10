# frozen_string_literal: true

require "net/imap"

# An IMAP server for tests. It lists its folders, finds messages by Message-ID
# and records what it's asked to do. `connect_to_imap` sends connections to it.
class FakeImapServer
  attr_reader :tried_logins, :selected, :searched, :stored, :copied, :appended, :appended_messages, :expunged, :lists, :created, :renamed, :deleted

  # folders: names, or [name, *attributes] for folders with SPECIAL-USE attributes like :Drafts
  # message_ids: { [folder, "<message-id>"] => [uid, ...] }
  # messages: { [folder, uid] => raw message }, for fetching them
  # namespace: what the server keeps the account's own folders under, like "INBOX."; it says so when it has NAMESPACE
  # counts: { folder => how many messages STATUS says it has }, nil for one it won't open; others have none
  # refuses_login: what the server answers a login with, when it turns every login down
  def initialize(folders: [ "INBOX" ], message_ids: {}, messages: {}, capabilities: %w[IMAP4REV1 UIDPLUS], namespace: "", delimiter: "/", counts: {},
                 refuses_login: nil, permanent_flags: [ :Seen, :Answered, :Flagged, :Deleted, :Draft, :* ], flags: {})
    @refuses_login = refuses_login
    @tried_logins = []
    @folders = folders
    @counts = counts
    @namespace = namespace
    @delimiter = delimiter
    @message_ids = message_ids
    @messages = messages
    @capabilities = capabilities
    @permanent_flags = permanent_flags
    @flags = flags
    @selected, @searched, @stored, @copied, @appended, @appended_messages, @expunged, @lists, @created, @renamed, @deleted = [], [], [], [], [], [], [], 0, [], [], []
  end

  def login(username, password)
    @tried_logins << [ username, password ]
    raise Net::IMAP::NoResponseError, Net::IMAP::TaggedResponse.new("A1", "NO", Net::IMAP::ResponseText.new(nil, @refuses_login), "") if @refuses_login
  end

  def logout = nil
  def disconnect = nil

  def capable?(capability) = @capabilities.include?(capability.to_s.upcase)

  # A plain EXPUNGE is recorded as :all, a UID EXPUNGE as its UIDs
  def expunge = @expunged << :all
  def uid_expunge(uids) = @expunged << uids

  # An appended message is found by its Message-ID afterwards, under a new UID
  def append(folder, message, flags, date = nil)
    @appended << [ folder, flags ]
    @appended_messages << { message: message, date: date }
    @message_ids[[ folder, "<#{Mail.new(message).message_id}>" ]] ||= [ 200 + @appended.size ]
  end

  def list(_reference, _pattern)
    @lists += 1
    @folders.map { |name, *attributes| Net::IMAP::MailboxList.new(attributes, @delimiter, name) }
  end

  def status(folder, _items)
    raise Net::IMAP::NoResponseError, Net::IMAP::TaggedResponse.new("A1", "NO", Net::IMAP::ResponseText.new(nil, "Mailbox doesn't exist"), "") if @counts.key?(folder) && @counts[folder].nil?

    { "MESSAGES" => @counts.fetch(folder, 0) }
  end

  def namespace
    Net::IMAP::Namespaces.new([ Net::IMAP::Namespace.new(@namespace, @delimiter, {}) ], [], [])
  end

  # A new folder is listed from then on
  def create(folder)
    @created << folder
    @folders += [ folder ]
  end

  def rename(old_folder, new_folder)
    @renamed << [ old_folder, new_folder ]
    @folders = @folders.map do |entry|
      name, *attrs = Array(entry)
      updated = if name == old_folder
        new_folder
      elsif name.start_with?("#{old_folder}/", "#{old_folder}.")
        "#{new_folder}#{name.delete_prefix(old_folder)}"
      else
        name
      end
      attrs.any? ? [ updated, *attrs ] : updated
    end
  end

  def delete(folder)
    @deleted << folder
    @folders = @folders.reject { |entry| Array(entry).first == folder }
  end

  def select(folder) = @selected << folder
  def uid_store(uids, action, flags) = @stored << [ uids, action, flags ]
  def uid_copy(uids, folder) = @copied << [ uids, folder ]

  def responses(type = nil)
    if type.to_s.upcase == "PERMANENTFLAGS"
      @permanent_flags.nil? ? [] : [ @permanent_flags ]
    else
      type ? [] : {}
    end
  end

  # Only fetches whole messages, from the selected folder
  def uid_fetch(uids, _attrs)
    Array(uids).filter_map do |uid|
      raw = @messages[[ @selected.last, uid ]]
      next unless raw

      attrs = { "UID" => uid, "BODY[]" => raw }
      attrs["FLAGS"] = @flags[[ @selected.last, uid ]] if @flags.key?([ @selected.last, uid ])
      Net::IMAP::FetchData.new(uid, attrs)
    end
  end

  # Only knows searches for a Message-ID header, in the selected folder
  def uid_search(criteria)
    @searched << criteria
    @message_ids.fetch([ @selected.last, criteria.last ], [])
  end
end

module FakeImapServerHelper
  # Every IMAP connection made in the block goes to the server
  def connect_to_imap(server)
    Net::IMAP.singleton_class.define_method(:new) { |*, **| server }
    yield
  ensure
    Net::IMAP.singleton_class.remove_method(:new)
  end

  # The IMAP and SMTP servers an account connects to in the block, e.g. to try its login
  def with_mail_servers(imap: FakeImapServer.new, smtp: SmtpTestHelper::FakeSmtp.new, &block)
    connect_to_imap(imap) { with_smtp(smtp, &block) }
  end
end

ActiveSupport.on_load(:active_support_test_case) do
  include FakeImapServerHelper
end
