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
  # uid_validities: { folder => what the folder's numbers are good for }, said on SELECT; others don't say
  # refuses_login: what the server answers a login with, when it turns every login down
  def initialize(folders: [ "INBOX" ], message_ids: {}, messages: {}, capabilities: %w[IMAP4REV1 UIDPLUS], namespace: "", delimiter: "/", counts: {},
                 refuses_login: nil, permanent_flags: [ :Seen, :Answered, :Flagged, :Deleted, :Draft, :* ], flags: {}, uid_validities: {})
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
    @uid_validities = uid_validities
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

  def uid_store(uids, action, flags)
    @stored << [ uids, action, flags ]
    folder = @selected.last
    Array(uids).each do |uid|
      key = [ folder, uid ]
      next unless @flags.key?(key)

      current = @flags[key].dup
      if action.to_s.start_with?("+")
        Array(flags).each do |flag|
          exists = flag.is_a?(String) ? current.any? { |f| f.is_a?(String) && f.casecmp?(flag) } : current.include?(flag)
          current << flag unless exists
        end
      elsif action.to_s.start_with?("-")
        Array(flags).each do |flag|
          if flag.is_a?(String)
            current.reject! { |f| f.is_a?(String) && f.casecmp?(flag) }
          else
            current.delete(flag)
          end
        end
      end
      @flags[key] = current
    end
  end

  def uid_copy(uids, folder) = @copied << [ uids, folder ]

  def responses(type = nil)
    if type.to_s.upcase == "PERMANENTFLAGS"
      flags = @permanent_flags.is_a?(Hash) ? @permanent_flags[@selected.last] : @permanent_flags
      flags.nil? ? [] : [ flags ]
    elsif type.to_s.upcase == "UIDVALIDITY"
      [ @uid_validities[@selected.last] ].compact
    elsif type.to_s.upcase == "EXISTS"
      [ @messages.keys.count { |folder, _uid| folder == @selected.last } ]
    else
      type ? [] : {}
    end
  end

  # Only fetches whole messages, from the selected folder
  def uid_fetch(uids, attrs)
    want_envelope = Array(attrs).any? { |attr| attr.to_s.upcase == "ENVELOPE" }
    Array(uids).filter_map do |uid|
      raw = @messages[[ @selected.last, uid ]]
      next unless raw

      data = { "UID" => uid, "BODY[]" => raw }
      data["FLAGS"] = @flags[[ @selected.last, uid ]].dup if @flags.key?([ @selected.last, uid ])
      if want_envelope
        parsed = Mail.read_from_string(raw)
        from_addr = Array(parsed.from).first
        mailbox, host = from_addr.to_s.split("@", 2)
        from_struct = mailbox.present? && host.present? ? [ Net::IMAP::Address.new(nil, nil, mailbox, host) ] : nil
        to_structs = Array(parsed.to).filter_map do |addr|
          mb, h = addr.to_s.split("@", 2)
          Net::IMAP::Address.new(nil, nil, mb, h) if mb.present? && h.present?
        end
        data["ENVELOPE"] = Net::IMAP::Envelope.new(
          parsed.date&.rfc2822, parsed.subject, from_struct, nil, nil,
          to_structs.presence, nil, nil, nil, parsed.message_id ? "<#{parsed.message_id}>" : nil
        )
        data["INTERNALDATE"] = Time.current
        data["FLAGS"] ||= []
      end
      Net::IMAP::FetchData.new(uid, data)
    end
  end

  # Knows searches for ALL (when messages are populated) and Message-ID header in the selected folder
  def uid_search(criteria)
    @searched << criteria
    if criteria == [ "ALL" ] && !@message_ids.key?([ @selected.last, "ALL" ])
      return @messages.keys.filter_map { |folder, uid| uid if folder == @selected.last }.sort
    end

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
