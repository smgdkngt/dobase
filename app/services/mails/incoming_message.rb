# frozen_string_literal: true

module Mails
  # Turns one message fetched over IMAP into the mail, attachments and calendar invite
  # Dobase stores for it.
  class IncomingMessage
    MAX_ATTACHMENT_SIZE = 25.megabytes
    # More than anyone attaches, and few enough to save during a sync
    MAX_ATTACHMENTS = 500
    # Parts within parts: a few levels in practice. Each level is read again by the one around it.
    MAX_DEPTH = 30
    # Where a multipart says what stands between its parts, and a line that may be that
    BOUNDARY = /^--([^\r\n]+)|boundary\*?\s*=\s*(?:[\w-]*'[^']*')?(?:"([^"\r\n]+)"|([^\s;"]+))/i
    MAX_PARSE_SECONDS = 10
    # How long a mail that couldn't be read is tried again: the server may have been busy
    TRIED_AGAIN_FOR = 1.hour
    # How much is shown of a mail that can't be read
    MAX_RAW_BYTES = 200_000
    # Shown where a byte is no letter in the mail's charset
    REPLACEMENT = "\uFFFD"
    # Charsets that mail with other letters in it names anyway
    UNSPECIFIC_CHARSET = /\A(us-ascii|utf-?8)\z/i
    # How long the server gets to move mail that was moved here (ImapSyncJob tries for a few minutes)
    AWAITING_MOVE = 15.minutes

    # `events`: who is told which mail is new here (Mails::SyncEvents, during a sync)
    def initialize(account, events: nil)
      @account = account
      @events = events
      @seen_keywords_by_thread = Hash.new { |hash, key| hash[key] = {} }
      @seen_statuses_by_thread = Hash.new { |hash, key| hash[key] = {} }
      @reconcilable_threads = Set.new
      @batching_keywords = false
    end

    # Defers tombstone and status-removal reconciliation until every message in a folder
    # fetch has been inspected, so reverse-UID fetching of a newer reply without keywords
    # cannot drop a tombstone before an older message in the same thread is processed.
    def batching_keywords
      previous = @batching_keywords
      @batching_keywords = true
      yield
    ensure
      @batching_keywords = previous
      reconcile_batched_keywords unless @batching_keywords
    end

    # The message as fetched with ENVELOPE, FLAGS, INTERNALDATE and BODY[]
    def save(msg, folder_name)
      save_email(msg, folder_name)
    end

    # Attachments saved before their Content-IDs were kept get them from the message
    # as fetched again, matched on name and size
    def fill_in_content_ids(email, raw_message)
      mail = parse_message_body(raw_message)[:mail] or return
      remaining = email.attachments.where(content_id: nil).to_a
      attachment_parts_of(mail).each do |part|
        content_id = content_id_of(part) or next
        attachment = remaining.find { |candidate| name_of(candidate.filename) == name_of(part.filename) && candidate.file_size == part.decoded.bytesize }
        next unless attachment

        attachment.update!(content_id: content_id)
        remaining.delete(attachment)
      end
    end

    # What the envelope says of a mail: enough to tell it from another with its Message-ID
    def told_of(msg)
      envelope = msg.attr["ENVELOPE"]
      from = envelope.from&.first
      sent_at = begin
        Time.parse(envelope.date.to_s)
      rescue
        msg.attr["INTERNALDATE"]
      end
      # A message without a Message-ID, or with an empty one ("<>"), is known by its UID
      message_id = envelope.message_id.to_s.delete("<>").strip.presence || "#{msg.attr['UID']}@#{@account.imap_host}"
      Message.new(message_id: message_id, from_address: from && "#{from.mailbox}@#{from.host}", subject: decode_rfc2047(envelope.subject), sent_at: sent_at)
    end

    private

    # Mail that was trashed, restored or filed here a moment ago is in its new folder
    # here at once, without a UID, while the server moves it a little later (ImapSyncJob).
    # A sync in between finds it in the folder it left: that is not new mail, and
    # saving it would put it back where it was just taken from. When the server never
    # moves it (the job gave up), the folder gets it back after a while. Sent mail and
    # drafts have no UID for reasons of their own.
    def awaiting_its_move?(told, folder_name)
      @account.messages.where(message_id: [ told.message_id, told.id_of_its_own ], uid: nil, updated_at: AWAITING_MOVE.ago..)
        .where.not(folder: [ folder_name, "Sent", "Drafts" ]).any? { |message| message.same_mail?(told) }
    end

    # The row of this mail in the folder, or a new one. Another mail there can have the same
    # Message-ID: that one stays what it is, and this one is known by an ID of its own.
    def row_for(told, folder_name, uid, undated:)
      in_folder = @account.messages.where(folder: folder_name)
      own_id = told.id_of_its_own
      rows = in_folder.where(message_id: [ told.message_id, own_id ]).to_a
      named = rows.find { |row| row.message_id == told.message_id }
      return named if named && (named.uid == uid || this_mail?(named, told, undated: undated))

      found = rows.find { |row| row.message_id == own_id }
      # Under its number, when what its ID was made of reads differently now
      found ||= in_folder.where(uid: uid).find { |row| row.message_id.sub(Message::OWN_ID, "") == told.message_id } if named
      found || @account.messages.new(message_id: named ? own_id : told.message_id, folder: folder_name)
    end

    # A row the server has under another number is this mail only when all is the same. In Sent
    # it can be the mail as it was kept here when it went out, which the server dates itself.
    # Mail without a date has the server's, which can be another in another folder.
    def this_mail?(row, told, undated:)
      return row.id_of_its_own == told.id_of_its_own if on_server?(row)

      row.same_mail?(told) || (row.folder == "Sent" && row.uid.nil?) ||
        (undated && %i[from_address subject body_plain].all? { |part| row[part] == told[part] })
    end

    # The folder has the mail twice, and the row is the other copy's
    def second_copy?(row, uid) = row.uid != uid && on_server?(row)

    # Its number is one the folder has: rows without it were let go of before (ImapSyncService#reconcile_local_messages)
    def on_server?(row)
      row.uid.present? && !row.archived? && (row.folder == Account::TRASH || !(row.trashed? || row.draft?))
    end

    def save_email(msg, folder_name)
      envelope = msg.attr["ENVELOPE"]
      uid = msg.attr["UID"]
      # A message moved away by another connection while this one fetched it can come back
      # from iCloud as a Message-ID and nothing else, with or without its UID and never with
      # the message itself: saved, that was an empty mail in the folder, and over a mail
      # saved before it emptied that one. The next sync fetches it again if it is still there.
      # Or with the message as nothing at all (""): mail from Amazon SES came so into the
      # inbox, two rows without a sender, subject or date (2026-11-16).
      return unless envelope && uid && msg.attr["BODY[]"].present?

      told = told_of(msg)
      message_id = told.message_id
      flags = msg.attr["FLAGS"] || []

      from = envelope.from&.first
      from_name = unquote(decode_rfc2047(from&.name))

      to_list = addresses_of(envelope.to)
      cc_list = addresses_of(envelope.cc)
      recipient_names = recipient_names_of(envelope.cc, envelope.to)

      # Parse the full message with the mail gem to extract text/html parts
      raw_message = msg.attr["BODY[]"]
      parsed = if known_as_unreadable?([ message_id, told.id_of_its_own ], folder_name, uid, raw_message)
        unreadable(raw_message, "as before")
      else
        parse_message_body(raw_message)
      end

      # Extract threading headers from parsed message
      parsed_mail = parsed[:mail]
      # A reply to several messages names them all; the first one is the one it hangs under
      in_reply_to = Array(parsed_mail&.in_reply_to).first rescue nil
      references_val = parsed_mail&.references rescue nil
      references_str = Array(references_val).join(" ") if references_val

      attachment_parts = parsed_mail ? attachment_parts_of(parsed_mail) : []
      has_attachments = attachment_parts.any?
      # Or with a message that is only its Message-ID: no sender, no subject, no date, no text.
      # Two GitHub mails came so into the inbox (2026-11-17), fetched while they were being
      # trashed here. That is no mail, and never takes the place of one saved before.
      return if nothing_but_an_id?(envelope, from, parsed, has_attachments)

      # A draft discarded here is in the server's trash as the mail it would go out as, quote
      # and all. It stays as it was written, to be a draft again when it's restored. Drafts
      # written here keep their Message-ID in angle brackets, except one that was sent off and taken back.
      if folder_name == Account::TRASH && (discarded = @account.messages.find_by(message_id: [ "<#{message_id}>", message_id ], folder: folder_name, draft: true))
        return discarded.update_columns(uid: uid)
      end

      # A message in several folders on the server has a copy here for each of them
      told.body_plain = safe_utf8(parsed[:plain])
      email = row_for(told, folder_name, uid, undated: envelope.date.blank?)
      return if email.persisted? && second_copy?(email, uid)

      is_new_email = email.new_record?
      # It may have taken longer than a sync has for one mail (ImapSyncService#fetch_again)
      unfinished = email.missing_since.present?
      # Not left among the account's messages, or saving the account saves it, as an empty mail
      return @account.messages.delete(email) if is_new_email && awaiting_its_move?(told, folder_name)
      # Mail archived here keeps its place in its folder, flagged archived, while the server has
      # it in the archive folder. In its folder again under a new UID, another mail program moved it back.
      # One without a UID may have been archived just now, with its move still to come.
      email.archived = false if email.archived? && @account.archive_folder.present? && email.uid != uid &&
        (email.uid.present? || email.updated_at < AWAITING_MOVE.ago)

      email.assign_attributes(
        folder: folder_name,
        uid: uid,
        missing_since: nil,
        subject: told.subject,
        from_address: told.from_address,
        from_name: from_name,
        to_addresses: to_list.to_json,
        cc_addresses: cc_list.to_json,
        recipient_names: recipient_names.presence,
        read: flags.include?(:Seen),
        starred: flags.include?(:Flagged),
        sent_at: told.sent_at,
        thread_id: nil
      )
      # Mail that was read before stays as it was then
      if is_new_email || parsed_mail
        email.assign_attributes(
          body_plain: told.body_plain,
          body_html: safe_utf8(parsed[:html]),
          in_reply_to: safe_utf8(in_reply_to),
          references: safe_utf8(references_str),
          list_unsubscribe: list_unsubscribe_of(parsed_mail),
          has_attachments: has_attachments
        )
      end
      # Mail in the server's trash shows in the trash here
      email.trashed = true if folder_name == Account::TRASH
      email.save!
      import_keywords(email, flags, is_new_email: is_new_email)
      @events&.arrived(email, msg.attr["INTERNALDATE"]) if is_new_email

      # Save attachments for new emails, or existing ones missing attachments
      if has_attachments && (is_new_email || unfinished || email.attachments.empty?)
        save_attachments(email, unfinished ? parts_without(email.attachments, attachment_parts) : attachment_parts)
      end

      # Detect and create calendar invites for new emails
      detect_calendar_invite(email, calendar_data_of(parsed_mail)) if is_new_email || (unfinished && email.calendar_invites.none?)
    end

    def import_keywords(email, flags, is_new_email: false)
      thread_key = email.thread_key
      return if thread_key.blank?

      extracted = Label.extract_from_flags(flags)
      @seen_keywords_by_thread[thread_key][email.id] = extracted[:keywords]
      @seen_statuses_by_thread[thread_key][email.id] = extracted[:statuses]

      # A brand-new reply joining an existing conversation arrives on IMAP without the
      # conversation's earlier keywords, so it must not clear existing tombstones or synced
      # status on its own.
      reconcilable = !is_new_email || !@account.messages_in_thread(thread_key).where.not(id: email.id).exists?

      if @batching_keywords
        @reconcilable_threads.add(thread_key) if reconcilable
        Label.import_from_imap(@account, thread_key, extracted[:keywords], reconcile_removed: false) if extracted[:keywords].any?
        ThreadStatus.sync_from_imap(@account, thread_key, extracted[:statuses], reconcile_removed: false) if extracted[:statuses].any?
      else
        union_keywords = @seen_keywords_by_thread[thread_key].values.flatten.uniq
        union_statuses = @seen_statuses_by_thread[thread_key].values.flatten.uniq
        Label.import_from_imap(@account, thread_key, union_keywords, reconcile_removed: reconcilable)
        ThreadStatus.sync_from_imap(@account, thread_key, union_statuses, reconcile_removed: reconcilable)
      end
    end

    def reconcile_batched_keywords
      @reconcilable_threads.each do |thread_key|
        union_keywords = @seen_keywords_by_thread[thread_key].values.flatten.uniq
        union_statuses = @seen_statuses_by_thread[thread_key].values.flatten.uniq
        Label.reconcile_removed_from_imap(@account, thread_key, union_keywords)
        ThreadStatus.sync_from_imap(@account, thread_key, union_statuses, reconcile_removed: true)
      end
      @reconcilable_threads.clear
    end

    def nothing_but_an_id?(envelope, from, parsed, has_attachments)
      from.nil? && envelope.subject.blank? && envelope.date.blank? && !has_attachments &&
        parsed[:plain].to_s.strip.empty? && parsed[:html].to_s.strip.empty?
    end

    # A group among the recipients ("undisclosed-recipients:;") is listed as a start and an
    # end without a host, around its members: those two aren't addresses
    def addresses_of(list)
      (list || []).select { |addr| addr.mailbox.present? && addr.host.present? }.map { |addr| "#{addr.mailbox}@#{addr.host}" }
    end

    def recipient_names_of(*lists)
      lists.flatten.compact.each_with_object({}) do |addr, names|
        next unless addr.mailbox.present? && addr.host.present?

        address = "#{addr.mailbox}@#{addr.host}".downcase
        name = unquote(decode_rfc2047(addr.name))&.strip
        names[address] = name if name.present? && !name.casecmp?(address)
      end
    end

    def detect_calendar_invite(email, calendar_data = nil)
      MailInviteDetectorService.new(email, calendar_data: calendar_data).detect_and_create_invite
    rescue StandardError => e
      Rails.logger.error("Failed to detect calendar invite for email #{email.id}: #{e.class}: #{e.message}")
      nil
    end

    def calendar_data_of(mail)
      return unless mail

      parts = mail.multipart? ? mail.all_parts : [ mail ]
      parts.find { |part| part.mime_type == "text/calendar" }&.decoded
    end

    def parse_message_body(raw_message)
      return { plain: nil, html: nil, mail: nil } if raw_message.blank?

      return unreadable(raw_message, "too many parts within parts") if too_deep?(raw_message.b)

      Timeout.timeout(MAX_PARSE_SECONDS) { read_message(raw_message) }
    rescue StandardError, SystemStackError => e
      unreadable(raw_message, e.message)
    end

    def too_deep?(raw)
      return false if raw.scan(%r{multipart/}i).size <= MAX_DEPTH

      named = Set.new
      open = []
      raw.scan(BOUNDARY) do |line, *name|
        next named << name.compact.first unless line

        line = line.rstrip
        line = line.delete_suffix("--") if (closes = named.exclude?(line) && line.end_with?("--"))
        next unless named.include?(line)

        if (level = open.index(line))
          open = open.first(closes ? level : level + 1)
        elsif !closes
          open << line
          return true if open.size > MAX_DEPTH
        end
      end
      false
    end

    # A mail that couldn't be read costs the same every time, and each sync has the newest ones again
    def known_as_unreadable?(message_ids, folder_name, uid, raw_message)
      plain = @account.messages.where(message_id: message_ids, folder: folder_name, uid: uid, body_html: nil)
        .where(created_at: ...TRIED_AGAIN_FOR.ago).pick(:body_plain)
      plain.present? && plain == safe_utf8(raw_message.byteslice(0, MAX_RAW_BYTES))
    end

    # The start of the mail as it was sent, so it is there and can be opened as it is
    def unreadable(raw_message, reason)
      Rails.logger.warn("Failed to parse email body: #{reason}")
      { plain: raw_message.byteslice(0, MAX_RAW_BYTES), html: nil, mail: nil }
    end

    def read_message(raw_message)
      mail = Mail.read_from_string(raw_message)

      # A mail without a Content-Type is plain text (RFC 2045, 5.2)
      mime_type = mail.mime_type || "text/plain"

      plain = if mail.multipart?
                text_of(mail.text_part)
      else
                mime_type.start_with?("text/") && mime_type != "text/html" ? text_of(mail) : nil
      end

      html = if mail.multipart?
               text_of(mail.html_part)
      else
               mime_type == "text/html" ? text_of(mail) : nil
      end

      # A mail with only HTML gets its text for the list's preview and for search
      plain ||= PlainText.from_html(safe_utf8(html)) if html.present?

      { plain: plain, html: html, mail: mail }
    end

    # The text of a part, in the charset its Content-Type names. Text that names none, or one
    # its bytes don't fit ("us-ascii" above text with accents), is UTF-8 when it reads as
    # that. Text without a single UTF-8 letter in it is Windows-1252, which is what mail
    # programs that don't say send. Bytes that are no letter either way are replaced.
    def text_of(part)
      return unless part

      bytes = part.body.decoded
      charset = part.charset.presence if part.has_content_type?
      # A charset Ruby can't read these bytes in counts as none
      named = (Mail::Encodings.transcode_charset(bytes, charset) rescue nil) if charset
      return named if named && named.exclude?(REPLACEMENT)

      utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
      if utf8.valid_encoding?
        utf8
      elsif (charset.nil? || charset.match?(UNSPECIFIC_CHARSET)) && utf8.scrub("").ascii_only?
        bytes.dup.force_encoding(Encoding::WINDOWS_1252).encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: REPLACEMENT)
      else
        named || utf8.scrub(REPLACEMENT)
      end
    end

    def attachment_parts_of(mail)
      parts = mail.multipart? ? mail.all_parts : [ mail ]
      parts.select do |part|
        part.attachment? && part.header[:content_disposition]&.disposition_type.to_s.downcase.in?(%w[attachment inline])
      end
    end

    # The mail's attachments that aren't saved yet: they are saved in the order they are in
    def parts_without(saved, parts)
      names = saved.map { |attachment| name_of(attachment.filename) }
      parts.first(MAX_ATTACHMENTS).reject do |part|
        index = names.index(name_of(part.filename))
        names.delete_at(index) if index
      end
    end

    def save_attachments(email, parts)
      Rails.logger.warn("Email #{email.id} has #{parts.size} attachments: the first #{MAX_ATTACHMENTS} are saved") if parts.size > MAX_ATTACHMENTS
      parts.first(MAX_ATTACHMENTS).each do |part|
        content = part.decoded
        next if content.bytesize > MAX_ATTACHMENT_SIZE

        filename = name_of(part.filename)
        content_type = part.mime_type || "application/octet-stream"
        attachment = email.attachments.create!(filename: filename, content_type: content_type, file_size: content.bytesize, content_id: content_id_of(part))
        attachment.file.attach(io: StringIO.new(content), filename: filename, content_type: content_type)
      rescue StandardError => e
        Rails.logger.error("Failed to save attachment #{part.filename} for email #{email.id}: #{e.message}")
      end
    end

    # As an attachment keeps it, also for one saved before names were cleaned
    def name_of(filename) = Attachment.normalize_value_for(:filename, safe_utf8(filename))

    def content_id_of(part)
      safe_utf8(part.content_id)&.delete("<>").presence
    end

    def list_unsubscribe_of(mail)
      return unless mail

      fields = Array(mail.header["List-Unsubscribe"])
      value = fields.filter_map do |field|
        raw = begin
          field.decoded.to_s
        rescue StandardError
          field.value.to_s
        end
        safe_utf8(raw)&.strip.presence
      end.join(", ").presence
      value&.truncate(2000)
    end

    def decode_rfc2047(str)
      return nil if str.nil?
      decoded = if str.match?(/=\?[^?]+\?[BQbq]\?[^?]+\?=/)
        Mail::Encodings.value_decode(str)
      else
        str
      end
      safe_utf8(decoded)
    rescue
      safe_utf8(str)
    end

    # Some servers hand over a name as it's written in the header, in quotes and with its
    # specials escaped: "Ann Example \(Acme\)" is Ann Example (Acme)
    def unquote(name)
      return name unless name&.match?(/\A\s*".*"\s*\z/m)
      name.strip[1..-2].gsub(/\\+(.)/m, '\1').strip
    end

    # Bytes without an encoding (net-imap hands some strings over that way) are read as UTF-8
    def safe_utf8(str)
      return nil if str.nil?
      str = str.dup.force_encoding(Encoding::UTF_8) if str.encoding == Encoding::BINARY
      return str.scrub(REPLACEMENT) if str.encoding == Encoding::UTF_8

      str.encode("UTF-8", invalid: :replace, undef: :replace, replace: REPLACEMENT)
    end
  end
end
