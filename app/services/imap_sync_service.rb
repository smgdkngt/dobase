# frozen_string_literal: true

require "net/imap"

class ImapSyncService
  class ConnectionError < StandardError; end
  class AuthenticationError < StandardError; end
  # The mail server wasn't reached, or the connection broke, while making a change there.
  # Making the change again is safe.
  class Unreachable < ConnectionError; end

  # Failures to find, connect to or keep talking to the mail server, which may pass
  UNREACHABLE = [ SocketError, Timeout::Error, IOError, OpenSSL::SSL::SSLError, Errno::ECONNREFUSED, Errno::ECONNRESET,
                  Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ETIMEDOUT, Errno::EPIPE, Net::IMAP::ByeResponseError ].freeze

  SPECIAL_FOLDERS = {
    "Sent" => [ :Sent, [ "Sent", "INBOX.Sent", "[Gmail]/Sent Mail", "Sent Messages", "Sent Items" ] ],
    "Drafts" => [ :Drafts, [ "Drafts", "INBOX.Drafts", "[Gmail]/Drafts", "Draft" ] ],
    "Trash" => [ :Trash, [ "Trash", "Deleted Messages", "Deleted Items", "INBOX.Trash", "[Gmail]/Trash", "Bin" ] ],
    "Junk" => [ :Junk, [ "Junk", "Spam", "INBOX.spam", "INBOX.Spam", "INBOX.Junk", "Junk E-mail", "Junk Email", "[Gmail]/Spam", "Bulk Mail" ] ]
  }.freeze
  ARCHIVE_FOLDER = [ :Archive, [ "Archive", "Archives", "INBOX.Archive" ] ].freeze

  # New mail fetched per folder per sync, newest first: a big folder fills in over several syncs
  BACKFILL_BATCH = 500
  # A folder bigger than this, like the archive of an old account, only gets its last three months
  FULL_SYNC_MAX = 10_000
  # Messages per FETCH, so a batch of full messages isn't held in memory at once
  FETCH_SLICE = 50
  # And per FETCH of no more than which message has which number
  NUMBERS_SLICE = 500
  # Mail gone from a folder that was numbered anew, when it is more than this many and more than
  # this part of the folder, is given time to turn up again: the server may still be filling it
  FEW_GONE = 20
  FEW_GONE_PART = 0.1
  MISSING_FOR = 1.day
  # For how long mail that took too long to save is fetched again, after it first came in
  FETCHED_AGAIN_FOR = 1.hour
  # A mail that takes longer to save is left for the next sync
  MAX_SECONDS_PER_MESSAGE = 60

  # `uid_validities`: the numbering the UIDs a change is about were given under, when that was
  # asked for a while ago (ImapSyncJob)
  def initialize(email_account, uid_validities: nil)
    @account = email_account
    @uid_validities = uid_validities
  end

  def sync_folders
    connect do |imap|
      mailboxes = imap.list("", "*") || []
      # The server's sent, drafts, trash and junk folders are known here as "Sent", "Drafts", "Trash" and "Junk"
      special = SPECIAL_FOLDERS.keys.index_by { |folder| find_special_folder(mailboxes, folder, imap: imap) }.except(nil)
      # Leave out Gmail's other system folders, and the server's other junk folders while they're empty
      spare_junk = junk_folders(mailboxes).reject { |name| special.key?(name) || message_count(imap, name).positive? }
      folders = mailboxes.map(&:name).reject { |f| (f.start_with?("[Gmail]/") && !special.key?(f)) || spare_junk.include?(f) }
      normalized = folders.map { |f| special.fetch(f, f) }.uniq
      special.each { |server_name, folder| adopt_special_folder(server_name, folder) }
      @account.update!(synced_folders: normalized.to_json, folder_prefix: folder_prefix(imap, mailboxes))
      adopt_archive_folder(mailboxes)
      normalized
    end
  end

  def with_connection(&block)
    connect(open_timeout: 15, &block)
  end

  def sync_inbox(limit: 50)
    @account.mark_syncing!

    connect do |imap|
      imap.select("INBOX")
      record_permanent_flags(imap)
      fetch_recent_emails(imap, "INBOX", limit)
    end

    @account.mark_synced!
    true
  rescue StandardError => e
    @account.mark_sync_error!(e.message)
    raise
  end

  def sync_sent(limit: 50)
    connect do |imap|
      sent_folder = find_sent_folder(imap)
      return unless sent_folder

      imap.select(sent_folder)
      file_sent_mail(imap, sent_folder) unless fetch_recent_emails(imap, "Sent", limit) == :not_listed
    end
  end

  # What this run saw happen to mail on the server, written down as events
  # (Mails::SyncEvents). `complete` when it got through every folder.
  def record_events(complete:)
    sync_events.record(complete: complete)
  end

  def sync_folder(folder_name, limit: 50)
    connect do |imap|
      # By the server's name for it: the trash or junk folder can be "Deleted Messages" or "INBOX.spam" there
      select_folder(imap, folder_name)
      fetch_recent_emails(imap, folder_name, limit)
    end
  # A folder the server can't open, or whose messages net-imap can't parse, shouldn't stop the other folders from syncing
  rescue Net::IMAP::NoResponseError, Net::IMAP::ResponseParseError => e
    Rails.logger.warn("Could not sync folder #{folder_name}: #{e.class}: #{e.message}")
  end

  # --- Changes made in Dobase, made on the server afterwards (ImapSyncJob, SyncDraftJob) ---
  # Each raises Unreachable when the server couldn't be reached, for the job to try again.
  # Setting a flag or deleting a message twice comes to the same as once, so those are tried
  # again wherever the connection broke. A move copies and a draft is added: once that has
  # gone to the server it may have arrived, and it isn't tried again (`unrepeatable!`).

  def mark_as_read(uid, folder: "INBOX")
    changing_server("mark email as read on IMAP") do |imap|
      select_folder(imap, folder)
      next if renumbered?(imap, folder)

      imap.uid_store(uid, "+FLAGS", [ :Seen ])
    end
  end

  def mark_as_unread(uid, folder: "INBOX")
    changing_server("mark email as unread on IMAP") do |imap|
      select_folder(imap, folder)
      next if renumbered?(imap, folder)

      imap.uid_store(uid, "-FLAGS", [ :Seen ])
    end
  end

  def set_starred(uid, starred, folder: "INBOX")
    changing_server("update starred flag on IMAP") do |imap|
      select_folder(imap, folder)
      next if renumbered?(imap, folder)

      if starred
        imap.uid_store(uid, "+FLAGS", [ :Flagged ])
      else
        imap.uid_store(uid, "-FLAGS", [ :Flagged ])
      end
    end
  end

  # A flag ("Seen", "Flagged") on mail that was moved, like archived mail, found by its Message-ID
  def set_flag_by_message_id(message_id, flag, on, folder:)
    changing_server("#{on ? "set" : "clear"} #{flag} on #{message_id} in #{folder}") do |imap|
      select_folder(imap, folder)
      uids = uids_of(imap, message_id, folder)
      imap.uid_store(uids, on ? "+FLAGS" : "-FLAGS", [ flag.to_sym ]) if uids.any?
    end
  end

  # Custom IMAP keywords (labels and status keywords) across all folders of a conversation
  # in a single IMAP connection. Resolves special folder names once, selects each folder once,
  # and batches UID STORE across known UIDs plus UIDs found by Message-ID in that folder.
  # Never touches system flags (\Flagged, \Seen, ...) or Apple flag bits ($MailFlagBit0-2).
  def update_thread_keywords(targets_by_folder, add: [], remove: [])
    return if @account.keywords_local_only? || targets_by_folder.blank?

    add_atoms = valid_keyword_atoms(add)
    remove_atoms = valid_keyword_atoms(remove)
    return if add_atoms.empty? && remove_atoms.empty?

    ordered_folders = targets_by_folder.keys.sort_by { |folder| folder.to_s.casecmp?("INBOX") ? 0 : 1 }

    changing_server("update thread keywords on IMAP") do |imap|
      server_names = ordered_folders.zip(server_folder_names(imap, *ordered_folders)).to_h

      ordered_folders.each do |folder|
        entry = targets_by_folder[folder]
        next if entry.blank?

        uids = Array(entry["uids"] || entry[:uids]).compact.uniq
        message_ids = Array(entry["message_ids"] || entry[:message_ids]).compact_blank.uniq
        next if uids.empty? && message_ids.empty?

        begin
          imap.select(server_names.fetch(folder, folder))
          record_permanent_flags(imap) if folder.to_s.casecmp?("INBOX")
          break if @account.keywords_local_only?

          uids = [] if renumbered?(imap, folder)
          if message_ids.any?
            found_uids = message_ids.flat_map { |message_id| uids_of(imap, message_id, folder) }
            uids = (uids + found_uids).uniq
          end
          next if uids.empty?

          imap.uid_store(uids, "-FLAGS", remove_atoms) if remove_atoms.any?
          imap.uid_store(uids, "+FLAGS", add_atoms) if add_atoms.any?
        rescue Net::IMAP::NoResponseError => e
          Rails.logger.warn("Could not update keywords in #{folder}: #{e.message}")
        end
      end
    end
  end

  # Custom IMAP keywords (labels and status keywords). Skips the server when PERMANENTFLAGS
  # lacked \* (supports_keywords == false). Never touches system flags (\Flagged, \Seen, ...)
  # or Apple flag bits ($MailFlagBit0-2).
  def update_keywords(uid, add: [], remove: [], folder: "INBOX")
    return if @account.keywords_local_only?

    add_atoms = valid_keyword_atoms(add)
    remove_atoms = valid_keyword_atoms(remove)
    return if add_atoms.empty? && remove_atoms.empty?

    changing_server("update keywords on IMAP") do |imap|
      select_folder(imap, folder)
      next if @account.keywords_local_only? || renumbered?(imap, folder)

      imap.uid_store(uid, "-FLAGS", remove_atoms) if remove_atoms.any?
      imap.uid_store(uid, "+FLAGS", add_atoms) if add_atoms.any?
    end
  end

  def update_keywords_by_message_id(message_id, add: [], remove: [], folder:)
    return if @account.keywords_local_only?

    add_atoms = valid_keyword_atoms(add)
    remove_atoms = valid_keyword_atoms(remove)
    return if add_atoms.empty? && remove_atoms.empty?

    changing_server("update keywords on #{message_id} in #{folder}") do |imap|
      select_folder(imap, folder)
      next if @account.keywords_local_only?

      uids = uids_of(imap, message_id, folder)
      next if uids.empty?

      imap.uid_store(uids, "-FLAGS", remove_atoms) if remove_atoms.any?
      imap.uid_store(uids, "+FLAGS", add_atoms) if add_atoms.any?
    end
  end

  # Makes the folder where the server keeps its folders ("Receipts" is "INBOX.Receipts" on
  # a server that has them inside the inbox), and answers the name it has there
  def create_folder(folder_name)
    server_name = connect do |imap|
      prefix = folder_prefix(imap, imap.list("", "*") || [])
      name = folder_name.start_with?(prefix) ? folder_name : "#{prefix}#{folder_name}"
      imap.create(name)
      name
    end
    sync_folders
    server_name
  end

  def rename_folder(old_name, new_name)
    raise ArgumentError, "Cannot rename system folder" unless @account.manageable_custom_folder?(old_name)

    server_name, delimiter = connect do |imap|
      mailboxes = imap.list("", "*") || []
      delimiter = mailboxes.find { |mailbox| mailbox.name == old_name }&.delim || mailboxes.first&.delim
      parent = delimiter && old_name.include?(delimiter) ? old_name[0..old_name.rindex(delimiter)] : folder_prefix(imap, mailboxes).to_s
      target = new_name.start_with?(parent) ? new_name : "#{parent}#{new_name}"
      raise ArgumentError, "Cannot rename to system folder" if @account.system_folder?(target)
      return old_name if target == old_name

      imap.rename(old_name, target)
      [ target, delimiter ]
    end

    @account.messages.where(folder: old_name).update_all(folder: server_name)
    @account.folder_renamed(old_name, server_name)
    if delimiter
      @account.messages.distinct.pluck(:folder).select { |folder| folder&.start_with?("#{old_name}#{delimiter}") }.each do |subfolder|
        renamed = "#{server_name}#{subfolder.delete_prefix(old_name)}"
        @account.messages.where(folder: subfolder).update_all(folder: renamed)
        @account.folder_renamed(subfolder, renamed)
      end
    end
    sync_folders
    server_name
  end

  def delete_folder(folder_name)
    raise ArgumentError, "Cannot delete system folder" unless @account.manageable_custom_folder?(folder_name)

    connect do |imap|
      imap.delete(folder_name)
    end
    @account.update!(synced_folders: (@account.server_folders - [ folder_name ]).to_json)
    RemoveFolderMailJob.perform_later(@account.id, folder_name, Current.user&.id)
    true
  end

  def save_draft(message)
    changing_server("save draft to IMAP") do |imap|
      raw = build_raw_email(message)
      drafts_folder = find_special_folder(imap.list("", "*"), "Drafts")

      # Delete old draft from server if it exists. A draft restored from the trash has no
      # UID in the drafts folder yet, and is found by its Message-ID.
      if drafts_folder
        imap.select(drafts_folder)
        # The drafts folder is synced nowhere else, so its numbering is followed here
        follow_numbering(imap, "Drafts")
        earlier = Mails::Message.where(id: message.id).pick(:uid) || find_by_message_id(imap, message.message_id)
        remove_from_folder(imap, earlier) if earlier.present?
      end

      # Upload new version
      if drafts_folder
        unrepeatable!
        imap.append(drafts_folder, raw, [ :Draft, :Seen ])
        # Get the UID of the just-appended message
        imap.select(drafts_folder)
        uids = imap.uid_search([ "HEADER", "Message-ID", message.message_id ])
        next if uids.empty?

        # Sent meanwhile (Mails::Message#start_sending!: in Sent, without a UID, under a new
        # Message-ID): the Drafts UID isn't the sent mail's, and the copy has no place in Drafts
        copy = Mails::Message.where(id: message.id, draft: true, message_id: message.message_id)
        if copy.update_all(uid: uids.last).zero?
          remove_from_folder(imap, [ uids.last ])
        else
          message.uid = uids.last
          message.clear_attribute_changes([ :uid ])
        end
      end
    end
  end

  # Found by its Message-ID when the folder was numbered anew since: only saving a draft follows that
  def delete_draft(uid, message_id: nil)
    return if uid.blank?

    changing_server("delete draft #{uid}") do |imap|
      select_folder(imap, "Drafts")
      uids = renumbered?(imap, "Drafts") ? (message_id ? find_by_message_id(imap, message_id) : []) : uid
      remove_from_folder(imap, uids) if Array(uids).any?
    end
  end

  # Takes one UID or several in the same folder
  def delete_message(uids, folder:)
    changing_server("delete email #{Array(uids).join(", ")} from #{folder}") do |imap|
      select_folder(imap, folder)
      uids = discarded_drafts(imap, folder, now_in: folder, uid: uids) if renumbered?(imap, folder)
      remove_from_folder(imap, uids) if Array(uids).any?
    end
  end

  def move_to_folder(uid, source_folder:, destination_folder:)
    changing_server("move email #{Array(uid).join(", ")} from #{source_folder} to #{destination_folder}") do |imap|
      source, destination = server_folder_names(imap, source_folder, destination_folder)
      imap.select(source)
      uid = discarded_drafts(imap, source_folder, now_in: destination_folder, uid: nil) if renumbered?(imap, source_folder)
      next if Array(uid).empty?

      unrepeatable!
      imap.uid_copy(uid, destination)
      remove_from_folder(imap, uid)
    end
  end

  def delete_message_by_message_id(message_id, folder:)
    changing_server("delete email #{message_id} from #{folder}") do |imap|
      select_folder(imap, folder)
      uids = uids_of(imap, message_id, folder)
      remove_from_folder(imap, uids) if uids.any?
    end
  end

  # A moved message gets a new UID in its new folder, so mail that was moved before, like
  # archived mail, is found by its Message-ID.
  def move_to_folder_by_message_id(message_id, source_folder:, destination_folder:)
    changing_server("move email #{message_id} from #{source_folder} to #{destination_folder}") do |imap|
      source, destination = server_folder_names(imap, source_folder, destination_folder)
      imap.select(source)
      uids = uids_of(imap, message_id, source_folder, moved: true)
      next if uids.empty?

      unrepeatable!
      imap.uid_copy(uids, destination)
      remove_from_folder(imap, uids)
    end
  end

  # Mail saved before attachments kept their Content-IDs shows the pictures in its text
  # once it has them, so it's fetched again for them
  def fill_in_content_ids
    messages = @account.messages.where("body_html LIKE ?", "%cid:%").where.not(uid: nil)
      .where(id: Mails::Attachment.where(content_id: nil).select(:mail_message_id))
      .select(:id, :mail_account_id, :uid, :folder)
    return if messages.none?

    connect do |imap|
      messages.group_by(&:folder).each do |folder, in_folder|
        select_folder(imap, folder)
        next if renumbered?(imap, folder)

        in_folder.each_slice(FETCH_SLICE) do |slice|
          by_uid = slice.index_by(&:uid)
          Array(imap.uid_fetch(slice.map(&:uid), [ "UID", "BODY.PEEK[]" ])).each do |msg|
            message = by_uid[msg.attr["UID"]]
            incoming_message.fill_in_content_ids(message, msg.attr["BODY[]"]) if message && msg.attr["BODY[]"]
          end
        end
      rescue Net::IMAP::NoResponseError => e
        Rails.logger.warn("Couldn't fetch the Content-IDs in #{folder}: #{e.message}")
      end
    end
  end

  # Logs in and out again, for an account that isn't saved yet (Mails::ConnectionCheck).
  # Raises what connecting raises: AuthenticationError for a login the server turns down.
  def check_login(timeout:)
    connect(open_timeout: timeout) { true }
  end

  def fetch_raw_email(message)
    connect(open_timeout: 15) do |imap|
      folder = @account.archived_on_server?(message) ? @account.archive_folder : (message.folder.presence || "INBOX")
      select_folder(imap, folder)

      uid = message.uid unless @account.archived_on_server?(message) || renumbered?(imap, folder)
      raw = fetch_body_by_uid(imap, uid) if uid.present?
      if raw.nil? && message.message_id.present?
        uids = uids_of(imap, @account.archived_on_server?(message) ? message.id_in_archive : message.message_id, folder)
        raw = fetch_body_by_uid(imap, uids.last) if uids.any?
      end
      raw
    end
  rescue Net::IMAP::NoResponseError, Net::IMAP::BadResponseError
    nil
  rescue *UNREACHABLE => error
    raise Unreachable, error.message
  end

  private

  def fetch_body_by_uid(imap, uid)
    fetched = Array(imap.uid_fetch([ uid ], [ "UID", "BODY.PEEK[]" ])).first
    fetched&.attr&.[]("BODY[]")
  rescue Net::IMAP::NoResponseError
    nil
  end

  def incoming_message
    @incoming_message ||= ::Mails::IncomingMessage.new(@account, events: sync_events)
  end

  def sync_events
    @sync_events ||= ::Mails::SyncEvents.new(@account)
  end

  # Connects for a change the server should get. A server that can't be reached raises
  # Unreachable as long as trying again can't make the change twice. Anything else, like a
  # server that turns the change down, is logged: trying again wouldn't help.
  def changing_server(description)
    @unrepeatable = false
    connect { |imap| yield imap }
  rescue Unreachable, *UNREACHABLE => error
    raise Unreachable, "Couldn't reach #{@account.imap_host} to #{description}: #{error.message}" unless @unrepeatable
    Rails.logger.error("Failed to #{description}: #{error.message}")
  rescue StandardError => error
    Rails.logger.error("Failed to #{description}: #{error.message}")
  end

  # What comes next may reach the server even when the connection breaks, and would be
  # done twice by trying again
  def unrepeatable!
    @unrepeatable = true
  end

  # open_timeout: how long to wait for the server to take the connection (Net::IMAP's own default is 30 seconds)
  def connect(open_timeout: nil)
    begin
      addresses = RemoteHost.addresses!(@account.imap_host)
    rescue RemoteHost::LookupFailed => e
      raise Unreachable, e.message
    rescue RemoteHost::Forbidden => e
      raise ConnectionError, e.message
    end

    ssl_options = if @account.imap_ssl
      {
        verify_mode: OpenSSL::SSL::VERIFY_PEER
      }
    else
      false
    end

    imap = RemoteHost::Imap.new(
      @account.imap_host,
      addresses: addresses,
      port: @account.imap_port,
      ssl: ssl_options,
      **{ open_timeout: open_timeout }.compact
    )

    begin
      begin
        imap.login(@account.username, @account.password)
      rescue Net::IMAP::NoResponseError
        raise AuthenticationError, Mails::Account::AUTHENTICATION_FAILED
      end
      yield imap
    ensure
      imap.logout rescue nil
      imap.disconnect rescue nil
    end
  end

  # Every folder is synced the same way, whatever the age of its mail (except in very big folders): messages
  # gone from the server are removed, new ones fetched, and the flags of the most
  # recent ones refreshed, so read and starred changes made in other clients show up.
  def fetch_recent_emails(imap, folder_name, limit)
    server_uids = (imap.uid_search([ "ALL" ]) || []).sort
    # A folder that has mail and finds none didn't answer: nothing is gone for that
    if server_uids.empty? && server_says(imap, "EXISTS").to_i.positive?
      Rails.logger.warn("#{folder_name} of mail account #{@account.id} has mail the server didn't list")
      return :not_listed
    end

    follow_numbering(imap, folder_name)
    sync_events.syncing(folder_name)
    reconcile_local_messages(folder_name, server_uids)
    settle_missing(imap, folder_name)
    forget_empty_copies(folder_name)

    existing_uids = @account.messages.where(folder: folder_name).where.not(uid: nil).pluck(:uid)
    new_uids = all_new = server_uids - existing_uids
    if server_uids.size > FULL_SYNC_MAX && !folder_name.in?(%w[INBOX Sent])
      new_uids &= imap.uid_search([ "SINCE", 3.months.ago.strftime("%d-%b-%Y") ]) || []
    end
    new_uids = new_uids.last(BACKFILL_BATCH)
    sync_events.unread(folder_name, all_new - new_uids)
    recent_existing = (server_uids & existing_uids).last(limit)
    uids = (new_uids + recent_existing).uniq.sort
    return if uids.empty?

    # No BODYSTRUCTURE: attachments are read from the full message. Some servers send
    # BODYSTRUCTUREs with NIL where a string belongs, and net-imap then drops the connection.
    incoming_message.batching_keywords do
      uids.reverse.each_slice(FETCH_SLICE) do |slice|
        messages = imap.uid_fetch(slice, [ "UID", "ENVELOPE", "FLAGS", "INTERNALDATE", "BODY.PEEK[]" ])
        Array(messages).each { |msg| save_message(msg, folder_name) }
      end
    end
  end

  # A UID only means something together with the UIDVALIDITY of its folder: a server that
  # restored or rebuilt a mailbox gives its mail new numbers, and says so with another one.
  # An old number is then no mail's, or another mail's. The mail here gets the numbers it has
  # now, by its Message-ID, and stays what it was: read, labelled, with its attachments. What the
  # account doesn't have yet is fetched after this, as ever. New numbers are no news (SyncEvents).
  def follow_numbering(imap, folder_name)
    validity = uid_validity(imap) or return
    known = @account.uid_validities[folder_name]
    return if known == validity
    return @account.remember_uid_validity(folder_name, validity) if known.nil?

    numbers = numbers_by_message_id(imap, folder_name)
    # No number is good until all are: a run that stops halfway is done again by the next
    @account.remember_uid_validity(folder_name, Mails::Account::NO_UID_VALIDITY)
    still_there = number_anew(folder_name, numbers)
    @account.remember_uid_validity(folder_name, validity)
    Rails.logger.info("#{folder_name} of mail account #{@account.id} was numbered anew on the server")

    # Mail archived here whose move there was still to be made, by a number it no longer has
    if still_there.any? && @account.archive_folder.present? && folder_name != @account.archive_folder
      ImapSyncJob.perform_later(@account.id, "move_to_folder", still_there, folder_name, @account.archive_folder)
    end
  end

  # The new numbers of the mail this account has in the folder. A server passes over a message it
  # can't read, or fails all that were asked for with it: what it didn't tell of is searched for,
  # each by its Message-ID, before it counts as gone. Drafts only that way: they are few, and one
  # that can't be read would keep the others from being saved.
  def numbers_by_message_id(imap, folder_name)
    ours = @account.messages.where(folder: folder_name).where.not(uid: nil)
      .select(:id, :message_id, :folder, :archived, :trashed, :draft, :from_address, :subject, :sent_at).index_by { |message| message.message_id.delete("<>") }
    server_uids = imap.uid_search([ "ALL" ]) || []
    numbers = {}
    told = folder_name == "Drafts" ? [] : tell_mails(imap, server_uids) do |mail, uid|
      own_id = mail.id_of_its_own
      next numbers[own_id] = uid if ours.key?(own_id)

      # Another mail with the Message-ID doesn't take the number from the one it is about
      message = ours[mail.message_id] or next
      numbers[mail.message_id] = uid if message.same_mail?(mail) || !(numbers.key?(mail.message_id) || kept_without_server?(message))
    end

    if (server_uids - told).any?
      (ours.keys - numbers.keys).each { |message_id| numbers[message_id] = number_of(imap, message_id, folder_name) }
    end
    numbers.compact
  end

  # The UID of the mail in the selected folder, nil when it isn't there, false when the server won't say
  def number_of(imap, message_id, folder)
    uids_of(imap, message_id, folder).last
  rescue Net::IMAP::NoResponseError, Net::IMAP::BadResponseError, Net::IMAP::DataFormatError => e
    Rails.logger.warn("Couldn't search for #{message_id}: #{e.message}")
    false
  end

  # Yields what the server says of each message (IncomingMessage#told_of) and its UID, and answers the UIDs it told of
  def tell_mails(imap, uids)
    told = []
    uids.each_slice(NUMBERS_SLICE) do |slice|
      Array(imap.uid_fetch(slice, [ "UID", "ENVELOPE", "INTERNALDATE" ])).each do |msg|
        next unless msg.attr["UID"] && msg.attr["ENVELOPE"]

        told << msg.attr["UID"]
        yield incoming_message.told_of(msg), msg.attr["UID"]
      end
    rescue Net::IMAP::NoResponseError => e
      Rails.logger.warn("Couldn't ask for the Message-IDs of #{slice.size} messages: #{e.message}")
    end
    told
  end

  # Mail that isn't in the folder anymore goes, except what is kept without the server having it
  # there (reconcile_local_messages): that is left without a number.
  # A server that is putting a mailbox back can say the new UIDVALIDITY while the folder is empty
  # or half full. When much is gone, it is left without a number and marked missing: it gets its
  # number when it is fetched, and goes after a day (settle_missing).
  # Answers the numbers of the archived mail the folder still has.
  def number_anew(folder_name, numbers)
    still_there = []
    missing_since = Time.current if much_gone?(folder_name, numbers)
    @account.messages.where(folder: folder_name).where.not(uid: nil).in_batches(of: NUMBERS_SLICE) do |batch|
      @account.transaction do
        batch.each do |message|
          # Mail without a Message-ID was named after its number here (IncomingMessage), which is
          # another mail's now. Its notes and labels go by that name too. It is fetched again.
          nameless = named_after_number?(message)
          message.rename_apart! if nameless

          uid = numbers[message.message_id.delete("<>")]
          missing = (missing_since && !nameless) || uid == false
          kept = kept_without_server?(message)
          next message.destroy unless uid || kept || missing

          message.update_columns(uid: uid || nil, missing_since: (missing_since || Time.current unless uid || kept))
          still_there << uid if uid && message.archived? && !message.trashed?
        end
      end
    end
    still_there
  end

  def much_gone?(folder_name, numbers)
    expected = @account.messages.where(folder: folder_name).where.not(uid: nil)
      .select(:id, :uid, :message_id, :folder, :archived, :trashed, :draft).reject { |message| kept_without_server?(message) || named_after_number?(message) }
    gone = expected.count { |message| numbers[message.message_id.delete("<>")].nil? }
    gone.positive? && (gone == expected.size || (gone > FEW_GONE && gone > expected.size * FEW_GONE_PART))
  end

  def named_after_number?(message) = message.message_id == "#{message.uid}@#{@account.imap_host}"

  def kept_without_server?(message)
    message.archived? || (message.folder != Mails::Account::TRASH && (message.trashed? || message.draft?))
  end

  # Mail that was missing for a day and still isn't there is gone. Searched for once more: of a
  # very big folder only the last months are fetched, so older mail that is back wasn't seen.
  def settle_missing(imap, folder_name)
    @account.messages.where(folder: folder_name, missing_since: ..MISSING_FOR.ago).find_each do |message|
      uid = number_of(imap, message.message_id, folder_name)
      next if uid == false

      if uid || kept_without_server?(message)
        message.update_columns(uid: uid, missing_since: nil)
      else
        sync_events.left(message.destroy)
      end
    end
  end

  # Whether the UIDs at hand are from before the selected folder was numbered anew: a change
  # by such a number would be made to another mail. The next sync finds the new numbers.
  def renumbered?(imap, folder)
    known = (@uid_validities || @account.uid_validities)[folder]
    # The account may have gone to another mailbox since the change was asked for
    known = Mails::Account::NO_UID_VALIDITY if @account.uid_validities[folder] == Mails::Account::NO_UID_VALIDITY
    return false if known.nil? || [ nil, known ].include?(uid_validity(imap))

    Rails.logger.warn("#{folder} of mail account #{@account.id} was numbered anew on the server, so its earlier UIDs aren't used")
    true
  end

  # The selected folder's, nil from a server that doesn't say
  def uid_validity(imap) = server_says(imap, "UIDVALIDITY")

  # What it said of the folder when it was selected
  def server_says(imap, what)
    Array(imap.responses(what)).last if imap.respond_to?(:responses)
  end

  # A fetch that came back without the message once saved an empty row for it: no
  # sender, no subject, no date, no text (Mails::IncomingMessage no longer does). Such
  # a row is let go of, so its UID is new again and the mail is fetched as it is now:
  # whole when the server has it, or not at all. One without a UID goes as well: two such
  # rows stayed in the inbox when their mail was trashed here while a sync fetched it (2026-11-17).
  def forget_empty_copies(folder_name)
    @account.messages.where(folder: folder_name, draft: false, sending: false, sent_at: nil, from_address: nil, subject: nil, has_attachments: false)
      .where("TRIM(COALESCE(body_plain, '')) = '' AND TRIM(COALESCE(body_html, '')) = ''")
      .find_each(&:destroy)
  end

  # A message that can't be saved shouldn't keep the rest of its folder, and after the inbox
  # the rest of the account, from syncing, nor one that takes forever. It's tried again on the next sync.
  def save_message(msg, folder_name)
    Timeout.timeout(MAX_SECONDS_PER_MESSAGE) { incoming_message.save(msg, folder_name) }
  rescue StandardError, SystemStackError => error
    fetch_again(folder_name, msg.attr["UID"]) if error.is_a?(Timeout::Error)
    Rails.error.report(error, context: { mail_account_id: @account.id, folder: folder_name, uid: msg.attr["UID"] })
  end

  # What was saved of a mail that took too long waits without its number, so the next sync
  # fetches it as new and saves the rest. The attachment it was at may have no file yet.
  # One that takes too long every time stays as far as it came.
  def fetch_again(folder_name, uid)
    message = @account.messages.where(created_at: FETCHED_AGAIN_FOR.ago..).find_by(folder: folder_name, uid: uid) or return

    message.attachments.where(created_at: (MAX_SECONDS_PER_MESSAGE + 1).seconds.ago..).order(:id).last&.destroy
    message.update_columns(uid: nil, missing_since: Time.current)
  end

  def reconcile_local_messages(folder_name, server_uids)
    # Remove local messages that no longer exist on the server in this folder.
    # Skip trashed/archived/draft rows — those are kept intentionally in other views.
    scope = @account.messages
      .where(folder: folder_name, archived: false)
      .where.not(uid: nil)
    # Mail in the server's trash is trashed here too, discarded drafts with it, and leaves when the server empties it
    scope = scope.where(trashed: false, draft: false) unless folder_name == Mails::Account::TRASH
    stale_uids = scope.pluck(:uid) - server_uids
    scope.where(uid: stale_uids).destroy_all.each { |message| sync_events.left(message) } if stale_uids.any?
  end

  # The email is already saved; a broken invite must not stop the rest of the batch from syncing.

  # Outlook sends invitations as an inline text/calendar part without a file name,
  # so they aren't saved as attachments

  # The parts a mail client lists as attachments: marked "attachment", or inline with a
  # file name (like pasted images). Parts without a disposition belong to the body.

  # Mail sent from here goes out over SMTP, and most servers don't keep a copy of that
  # (Gmail and Office 365 do). Sent mail that has no copy on the server yet gets one, so
  # other mail programs show it too. A copy the server made itself is found by its
  # Message-ID and not added again. Either way the mail gets the UID of the copy. Mail that
  # is still being sent waits until it has gone out. Missing mail had a copy (number_anew).
  def file_sent_mail(imap, sent_folder)
    @account.messages.where(folder: "Sent", uid: nil, missing_since: nil, draft: false, sending: false, trashed: false, archived: false).find_each do |message|
      uid = uids_of(imap, message.message_id, "Sent").last
      unless uid
        imap.append(sent_folder, build_raw_email(message), [ :Seen ], message.sent_at || Time.current)
        uid = uids_of(imap, message.message_id, "Sent").last
      end
      message.update_column(:uid, uid) if uid
    rescue Net::IMAP::Error, ActiveStorage::FileNotFoundError => e
      Rails.logger.warn("Could not file sent email #{message.id} on the server: #{e.class}: #{e.message}")
    end
  end

  # A search matches parts of a header, so it's done with the angle brackets: only this whole Message-ID matches
  def find_by_message_id(imap, message_id)
    imap.uid_search([ "HEADER", "Message-ID", "<#{message_id.delete("<>")}>" ]) || []
  end

  # The numbers in the selected folder of the mail that is known by this ID there. Another mail
  # can have its Message-ID too: then what the server says of each tells which it is.
  def uids_of(imap, message_id, folder, moved: false)
    uids = find_by_message_id(imap, message_id)
    real = message_id.sub(Mails::Message::OWN_ID, "")
    if uids.empty? && real != message_id
      return own_ids_of(imap, find_by_message_id(imap, real)).select { |_, own_id| own_id == message_id }.keys
    end
    return uids unless uids.many? || others_number?(message_id, folder, uids)

    own_ids = own_ids_of(imap, uids)
    return uids if own_ids.empty?

    known = @account.messages.where(message_id: own_ids.values).pluck(:folder, :message_id)
    own_ids = own_ids.reject { |_, own_id| known.include?([ folder, own_id ]) }
    return own_ids.keys if own_ids.values.uniq.size < 2

    # One that has its number here is found by that, so it's another the ID is about
    named = @account.messages.where(message_id: message_id).to_a
    named = named.reject { |message| message.folder == folder && own_ids.key?(message.uid) }.presence || named
    # The mail may go by another ID by now, in the folder it was moved to here
    choices = [ named.map(&:id_of_its_own), (known.map(&:last) if moved) ].compact
    choices.map { |ids| own_ids.select { |_, own_id| ids.include?(own_id) }.keys }.find(&:any?) || []
  end

  def others_number?(message_id, folder, uids)
    @account.messages.where(folder: folder, uid: uids).pluck(:message_id).any? { |id| id != message_id && id.sub(Mails::Message::OWN_ID, "") == message_id }
  end

  # By UID, the ID each would have if it had to be told from another with its Message-ID
  def own_ids_of(imap, uids)
    {}.tap { |own_ids| tell_mails(imap, uids) { |mail, uid| own_ids[uid] = mail.id_of_its_own } }
  end

  # Drafts thrown away here that are still in the drafts folder, after that was numbered anew:
  # it isn't synced, so nothing else would put this right later
  def discarded_drafts(imap, folder, now_in:, uid:)
    return [] unless folder == "Drafts"

    @account.messages.where(folder: now_in, draft: true, trashed: true, uid: uid).pluck(:message_id)
      .flat_map { |message_id| find_by_message_id(imap, message_id) }
  end

  def find_sent_folder(imap)
    find_special_folder(imap.list("", "*"), "Sent")
  end

  def select_folder(imap, folder)
    imap.select(server_folder_names(imap, folder).first)
    record_permanent_flags(imap) if folder.to_s.casecmp?("INBOX")
  end

  # Records whether the server accepts custom keywords (PERMANENTFLAGS includes \*).
  def record_permanent_flags(imap)
    return unless imap.respond_to?(:responses)

    responses = imap.responses("PERMANENTFLAGS")
    return if responses.blank?

    flags = Array(responses.last)
    supported = flags.any? { |flag| flag == :* || flag.to_s == "*" || flag.to_s == "\\*" }
    @account.update_column(:supports_keywords, supported) if @account.supports_keywords != supported
  end

  def valid_keyword_atoms(keywords)
    Array(keywords).filter_map do |keyword|
      next if keyword.is_a?(Symbol)

      atom = keyword.to_s
      next unless ::Mails::Label.valid_imap_atom?(atom)
      next if atom.start_with?("\\") || atom.match?(/\A\$MailFlagBit[0-2]\z/i)

      atom
    end.uniq
  end

  # A plain EXPUNGE removes every message flagged \Deleted in the folder, also ones another
  # mail client flagged without removing them. UID EXPUNGE removes only these messages. On a
  # server without it the others lose their flag for a moment (RFC 4549, 4.2.4).
  def remove_from_folder(imap, uids)
    if imap.capable?("UIDPLUS") || imap.capable?("IMAP4rev2")
      imap.uid_store(uids, "+FLAGS", [ :Deleted ])
      return imap.uid_expunge(uids)
    end

    others = Array(imap.uid_search([ "DELETED" ])) - Array(uids)
    imap.uid_store(others, "-FLAGS", [ :Deleted ]) if others.any?
    begin
      imap.uid_store(uids, "+FLAGS", [ :Deleted ])
      imap.expunge
    ensure
      imap.uid_store(others, "+FLAGS", [ :Deleted ]) if others.any?
    end
  end

  # Sent mail and drafts are kept in "Sent" and "Drafts" here, whatever the server calls
  # those folders ("[Gmail]/Sent Mail", "INBOX.Drafts", ...). Lists the server's folders at most once.
  def server_folder_names(imap, *folders)
    mailboxes = imap.list("", "*") if folders.intersect?(SPECIAL_FOLDERS.keys)
    folders.map { |folder| (mailboxes && find_special_folder(mailboxes, folder, imap: imap)) || folder }
  end

  # Mail synced from a special folder before it was known as one (like iCloud's "Deleted
  # Messages", synced as a folder of its own before the trash was) moves under its name here
  def adopt_special_folder(server_name, folder)
    return if server_name == folder

    earlier = @account.messages.where(folder: server_name)
    return unless earlier.exists?

    earlier.where(message_id: @account.messages.where(folder: folder).select(:message_id)).find_each { |message| message.make_way_in(folder) }
    # Beside mail that has its numbers from another folder of the server, neither's are good
    mixed = @account.messages.where(folder: folder).where.not(uid: nil).exists?
    earlier.update_all(folder: folder, **(folder == Mails::Account::TRASH ? { trashed: true, trashed_at: Time.current } : {}))
    @account.folder_renamed(server_name, folder)
    @account.remember_uid_validity(folder, Mails::Account::NO_UID_VALIDITY) if mixed
  end

  # An account without an archive folder of its own archives to the server's. Mail archived
  # before that moves there too, or other mail programs keep showing it in the inbox.
  def adopt_archive_folder(mailboxes)
    return if @account.archive_folder.present?
    archive_folder = find_folder(mailboxes, *ARCHIVE_FOLDER) or return

    @account.update!(archive_folder: archive_folder)
    @account.messages.archived.not_trashed.not_draft.where(folder: "INBOX").where.not(uid: nil).find_each do |message|
      ImapSyncJob.perform_later(@account.id, "move_to_folder", message.uid, "INBOX", archive_folder)
    end
  end

  # What the server puts in front of every folder of the account's own: "INBOX." where they
  # live inside the inbox (Dovecot and Courier as many hosts set them up), nothing on most
  # others. The server says so as its personal namespace (RFC 2342). One that doesn't say
  # is taken to have its folders inside the inbox when every folder it lists is.
  def folder_prefix(imap, mailboxes)
    return imap.namespace.personal.first&.prefix.to_s if imap.capable?("NAMESPACE")

    inside_inbox = "INBOX#{mailboxes.first&.delim}"
    others = mailboxes.map(&:name).reject { |name| name.casecmp?("INBOX") }
    others.any? && others.all? { |name| name.start_with?(inside_inbox) } ? inside_inbox : ""
  # A server that won't answer keeps the prefix it had: the names only show longer without one
  rescue Net::IMAP::NoResponseError, Net::IMAP::BadResponseError
    @account.folder_prefix
  end

  def find_special_folder(mailboxes, folder, imap: nil)
    return find_junk_folder(imap, mailboxes) if folder == "Junk" && imap

    attribute, names = SPECIAL_FOLDERS[folder]
    find_folder(mailboxes, attribute, names) if attribute
  end

  # A host can have several junk folders: Dovecot's "Spam" marked \Junk, the spam filter's
  # "INBOX.spam" beside it, webmail's "Junk". The one mail lands in is the one with mail in
  # it: the fullest is the junk folder, and with all of them empty the one the server marks,
  # then the first by name.
  def find_junk_folder(imap, mailboxes)
    candidates = junk_folders(mailboxes)
    return candidates.first if candidates.size < 2

    candidates.each_with_index.max_by { |name, index| [ message_count(imap, name), -index ] }.first
  end

  # The folders that may be the junk folder: those the server marks, then those named so
  def junk_folders(mailboxes)
    attribute, names = SPECIAL_FOLDERS["Junk"]
    marked = mailboxes.select { |mailbox| mailbox.attr.include?(attribute) }.map(&:name)
    (marked + names.select { |name| mailboxes.any? { |mailbox| mailbox.name == name } }).uniq
  end

  # How many messages a folder has; one the server won't open counts for less than an empty one
  def message_count(imap, folder)
    @message_counts ||= {}
    @message_counts[folder] ||= begin
      imap.status(folder, [ "MESSAGES" ])["MESSAGES"].to_i
    rescue Net::IMAP::NoResponseError, Net::IMAP::BadResponseError
      -1
    end
  end

  # The folder the server marks with the SPECIAL-USE attribute (RFC 6154),
  # or else the first one with a name servers commonly use
  def find_folder(mailboxes, attribute, names)
    mailboxes.find { |mailbox| mailbox.attr.include?(attribute) }&.name ||
      names.find { |name| mailboxes.any? { |mailbox| mailbox.name == name } }
  end

  def build_raw_email(message)
    mail = Mail.new
    mail.message_id = message.id_on_server
    mail.from = message.from_name.present? ? Mail::Address.new(message.from_address).tap { |address| address.display_name = message.from_name }.to_s : message.from_address
    mail.to = JSON.parse(message.to_addresses || "[]")
    mail.cc = JSON.parse(message.cc_addresses || "[]") if message.cc_addresses.present?
    mail.subject = message.subject
    mail.date = message.sent_at || Time.current
    mail.in_reply_to = message.answered_message&.id_on_server || message.in_reply_to if message.in_reply_to.present?
    mail.references = message.references if message.references.present?

    attachments = message.attachments.select { |attachment| attachment.file.attached? }
    # Pictures shown in the text by their Content-ID (a sent quote's) go inline, like a draft's quote
    pictures, files = attachments.partition { |attachment| attachment.content_id.present? }
    quote = Mails::Quote.of(message)
    inline_images = pictures.map { |picture| picture.slice(:filename, :content_type, :content_id).symbolize_keys.merge(content: picture.file.download) }
    inline_images += quote.inline_images if quote
    html = message.outgoing_html
    text = quote ? Mails::PlainText.from_html(html) : message.body_plain

    if html.present?
      # A forwarded draft carries the attachments it will be sent with, next to the text and HTML
      if files.any? || inline_images.any?
        mail.part(content_type: "multipart/alternative") { |alternative| add_text_and_html(alternative, html, text) }
      else
        add_text_and_html(mail, html, text)
      end
    elsif files.any?
      mail.text_part = Mail::Part.new(content_type: "text/plain; charset=UTF-8", body: message.body_plain || "")
    else
      mail.body = message.body_plain || ""
      mail.content_type = "text/plain; charset=UTF-8"
    end

    files.each do |attachment|
      mail.add_file(filename: attachment.filename, content: attachment.file.download, content_type: attachment.content_type.presence || "application/octet-stream")
    end
    Mails::Quote.add_inline_images(mail, inline_images) if html.present?

    mail.to_s
  end

  def add_text_and_html(mail, html, text)
    # Styled like sent mail, so other mail programs show the draft the way the editor does
    mail.html_part = Mail::Part.new(content_type: "text/html; charset=UTF-8", body: Mails::OutgoingHtml.from(html))
    mail.text_part = Mail::Part.new(content_type: "text/plain; charset=UTF-8", body: text) if text.present?
  end
end
