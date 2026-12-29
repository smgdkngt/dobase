# frozen_string_literal: true

module Mails
  class Message < ApplicationRecord
    self.table_name = "mail_messages"

    belongs_to :account, class_name: "Mails::Account", foreign_key: "mail_account_id"
    has_many :attachments, class_name: "Mails::Attachment", foreign_key: "mail_message_id", inverse_of: :message, dependent: :destroy
    has_many :calendar_invites, class_name: "Calendars::Invite", foreign_key: "mail_message_id", dependent: :destroy
    # The mail a draft answers or forwards, added below its text when it goes out (Mails::Quote):
    # as it was written, or as quote_html has it once it was changed while writing
    belongs_to :quoted_message, class_name: "Mails::Message", optional: true

    # The marks of a quote (TrailingQuote::STARTS) and the words above a forward, anywhere in the HTML
    QUOTES_ANOTHER = /<blockquote|divRplyFwdMsg|gmail_quote|moz-cite-prefix|yahoo_quoted|forwarded message|doorgestuurd bericht|weitergeleitete nachricht|message transf[ée]r[ée]/i
    CONTENT_ID_URL = /\bcid:[^"'\s)>]+/i
    INLINE_IMAGE_MAX_SIZE = 5.megabytes
    IMAP_FLAGS = { read: "Seen", starred: "Flagged" }.freeze
    PREVIEW_JOINER = /(?<=[\p{L}\p{M}\p{Extended_Pictographic}\uFE0F\u{1F3FB}-\u{1F3FF}&&[^\u034F]])[\u200C\u200D](?=[\p{L}\p{Extended_Pictographic}])/
    PREVIEW_FLAG_TAGS = /(?<=\u{1F3F4})[\u{E0020}-\u{E007F}]+/
    PREVIEW_BLANK = /[\u115F\u1160\u3164\uFFA0\u2800]/
    PREVIEW_UNSEEN = /(#{PREVIEW_JOINER}|#{PREVIEW_FLAG_TAGS})|#{Event::UNSEEN}/

    validates :message_id, presence: true, uniqueness: { scope: %i[mail_account_id folder] }

    # When a message went to the trash: the trash is emptied of messages older than 30 days
    before_save -> { self.trashed_at = trashed? ? Time.current : nil }, if: :trashed_changed?

    scope :trashed, -> { where(trashed: true) }
    scope :not_trashed, -> { where(trashed: false) }
    scope :archived, -> { where(archived: true) }
    scope :not_archived, -> { where(archived: false) }
    scope :with_attachments, -> { where(has_attachments: true) }

    # Mail with every word of the query in its subject, people, text or file names
    # (Mails::SearchIndex), with how well it matched as `mail_hits.hit_score`
    scope :search, ->(query) {
      parsed = query.is_a?(SearchQuery) ? query : SearchQuery.parse(query)
      parsed.apply(all)
    }

    scope :not_draft, -> { where(draft: false) }
    scope :inbox, -> { where(folder: "INBOX").not_trashed.not_draft }
    scope :sent, -> { where(folder: "Sent").not_trashed.not_draft }
    scope :junk, -> { where(folder: Account::JUNK).not_trashed.not_draft }
    scope :drafts, -> { where(draft: true).not_trashed }
    scope :unread, -> { where(read: false) }
    scope :starred, -> { where(starred: true).not_trashed.not_draft }

    # Of two different mails with one Message-ID in a folder, the second is known here by that ID
    # with this in front of it (id_of_its_own)
    OWN_ID = /\A[0-9a-f]{32}\+(?=.)/

    scope :in_thread, ->(thread_id) { where(thread_id: thread_id).order(sent_at: :asc) }

    before_save :set_thread_id
    # A draft restored from the trash, or sent, isn't waited for in the folder it was missing from
    before_save -> { self.missing_since = nil }, if: -> { draft_changed? || (draft? && folder_changed?) }
    after_save :follow_thread_key_change, if: -> { saved_change_to_thread_id? || saved_change_to_message_id? }

    # What the search index holds of a message
    SEARCHED = %w[subject from_name from_address to_addresses cc_addresses bcc_addresses recipient_names body_plain].freeze
    # Every new message, also one saved again in the same transaction (its last changes are then those)
    after_create_commit -> { SearchIndex.write(id) }
    after_update_commit -> { SearchIndex.write(id) }, if: -> { saved_changes.keys.intersect?(SEARCHED) }
    after_destroy_commit -> { SearchIndex.remove(id) }

    def to_addresses_list
      return [] if to_addresses.blank?
      JSON.parse(to_addresses)
    rescue JSON::ParserError
      []
    end

    def to_addresses_list=(list)
      self.to_addresses = list.to_json
    end

    def cc_addresses_list
      return [] if cc_addresses.blank?
      JSON.parse(cc_addresses)
    rescue JSON::ParserError
      []
    end

    def cc_addresses_list=(list)
      self.cc_addresses = list.to_json
    end

    # A draft has a Bcc and keeps it when the compose page sends it: mail that came in doesn't show one
    def bcc_addresses_list
      return [] if bcc_addresses.blank?
      JSON.parse(bcc_addresses)
    rescue JSON::ParserError
      []
    end

    # Everyone it went to
    def recipient_addresses
      to_addresses_list + cc_addresses_list + bcc_addresses_list
    end

    def recipient_names=(names)
      normalized = if names.is_a?(Hash)
        names.each_with_object({}) do |(address, name), cleaned|
          key = address.to_s.strip.downcase
          value = name.to_s.strip
          cleaned[key] = value if key.present? && value.present? && !value.casecmp?(key)
        end
      end
      super(normalized.presence)
    end

    def recipient_names_hash
      names = {}
      recipient_addresses.each do |entry|
        next unless entry.to_s.include?("<")

        recipient = Recipient.from(entry.to_s)
        names[recipient.address.downcase] = recipient.name if recipient.name.present? && !recipient.name.casecmp?(recipient.address)
      end
      if recipient_names.is_a?(Hash)
        recipient_names.each do |address, name|
          key = address.to_s.strip.downcase
          value = name.to_s.strip
          names[key] = value if key.present? && value.present? && !value.casecmp?(key)
        end
      end
      names
    end

    # A draft about something dropped on the mail tool (Dropped): its title, a link back
    # to it with a few of its words, and its files
    def take(dropped, base_url:)
      self.subject = dropped.title
      self.body_html = dropped.html(base_url)
      dropped.blobs.each do |blob|
        attachments.build(filename: blob.filename.to_s, content_type: blob.content_type, file_size: blob.byte_size).file.attach(blob)
      end
      self.has_attachments = attachments.any?
      self
    end

    # Attachments of other mail, like the one a draft forwards. The copies share the
    # stored file with the original.
    def copy_attachments(originals)
      originals.each do |original|
        next unless original.file.attached?

        attachments.build(original.slice(:filename, :content_type, :file_size)).file.attach(original.file.blob)
      end
      self.has_attachments = attachments.any?
    end

    # Files of a saved draft taken off in the compose form (only its own)
    def remove_attachments(ids)
      attachments.where(id: ids).destroy_all
      self.has_attachments = attachments.reload.any?
    end

    # Files uploaded with the compose form
    def attach_uploads(files)
      files.each do |file|
        attachments.build(filename: file.original_filename, content_type: file.content_type, file_size: file.size).file.attach(file)
      end
      self.has_attachments = attachments.any?
    end

    def body
      body_html.presence || body_plain
    end

    # The text part, or the text of the HTML part for HTML-only messages. Drafts
    # are written as HTML and their text part is a copy of it, so they use the HTML.
    def plain_text_body
      if body_html.present? && (body_plain.blank? || draft?)
        PlainText.from_html(body_html)
      else
        body_plain.to_s
      end
    end

    def display_from
      from_name.presence || from_address
    end

    # Strips invisible formatting/filler characters (preheader padding) and collapses
    # all Unicode whitespace (including NBSP) to a single space, while keeping ZWJ/ZWNJ
    # between visible characters, flag tag sequences after U+1F3F4, and turning blank
    # fillers into spaces.
    def self.preview_text(text, length: 120, **truncate_options)
      return "" if text.blank?

      text.to_s
        .gsub(PREVIEW_BLANK, " ")
        .gsub(PREVIEW_UNSEEN) { $1.to_s }
        .gsub(/[[:space:]]+/, " ")
        .strip
        .truncate(length, **truncate_options)
    end

    def preview
      self.class.preview_text(body_plain)
    end

    # What a closed message in its conversation starts with: its own words on one line,
    # without the mail it quotes at its end
    def snippet
      text = if body_html.present? && (body_plain.blank? || draft?)
        PlainText.from_html(TrailingQuote.strip_html(body_html))
      else
        TrailingQuote.split_text(body_plain.to_s).first
      end
      self.class.preview_text(text, length: 200, separator: " ")
    end

    # The attachments the HTML shows as pictures (<img src="cid:...">), by the ID it uses
    def inline_images
      @inline_images ||= shown_content_ids.filter_map do |id|
        image = attachments.find { |attachment| attachment.content_id?(id) }
        [ id, image ] if image&.file&.attached? && image.file_size.to_i <= INLINE_IMAGE_MAX_SIZE
      end.to_h
    end

    # The rest are listed below the message
    def listed_attachments
      attachments.to_a - inline_images.values
    end

    # The HTML (the message's own, or what was made of it) with each picture's cid: link
    # as the block gives it
    def body_html_with_image_urls(html = body_html)
      html.to_s.gsub(CONTENT_ID_URL) { |url| (image = inline_images[content_id_of(url)]) ? yield(image) : url }
    end

    # The quote as someone changed it, kept the way mail is shown (Mails::ReadableHtml).
    # Nothing given is the quoted mail as it was written.
    def quote_html=(html)
      super(html.blank? ? nil : ReadableHtml.new(html).to_s)
    end

    # The text written here, then the mail it answers or forwards, as it goes out
    def outgoing_html
      [ body_html, Quote.of(self)&.to_html ].compact.join
    end

    # A draft that is sent off: out of Drafts and into Sent from that moment, where its
    # conversation shows it, under the Message-ID it goes out with. SendMailJob sends it.
    def start_sending!
      ImapSyncJob.perform_later(account.id, "delete_draft", uid, "Drafts", message_id) if uid
      # Mail that starts a conversation is its thread
      self.thread_id = nil if thread_id == message_id
      update!(draft: false, sending: true, send_started_at: nil, folder: "Sent", uid: nil, message_id: "#{SecureRandom.uuid}@#{account.smtp_host}")
    end

    # Which save of a draft this is, for SyncDraftJob: every save changes it (the compose
    # form gives sent_at a new time), the UID its server copy gets doesn't (update_column)
    def sync_version
      updated_at && ((updated_at.to_i * 1_000_000) + updated_at.usec)
    end

    # The mail server didn't take it: a draft again, to change or send once more
    def back_to_drafts!
      update!(draft: true, sending: false, send_started_at: nil, folder: "Drafts", trashed: false, archived: false)
    end

    # Taking back and sending each go through one conditional update, of the same row
    # (SQLite has one writer at a time): whichever comes first, the other finds nothing.
    WAITING_TO_BE_SENT = { sending: true, draft: false, send_started_at: nil }.freeze

    # Undo after Send: a draft again, as long as SendMailJob hasn't taken it yet. False
    # when it has: then it's on its way.
    def take_back!
      transaction do
        # Nothing between the two writes is seen elsewhere, so no sync takes it for sent mail
        raise ActiveRecord::Rollback unless self.class.where(id: id, **WAITING_TO_BE_SENT).update_all(sending: false) == 1

        reload.back_to_drafts!
        true
      end || false
    end

    # SendMailJob's, before it sends: from here on it can't be taken back. False when it was,
    # and when it has been sent off again since under another Message-ID (sent_as).
    def claim_for_sending!(sent_as = nil)
      waiting = self.class.where(id: id, **WAITING_TO_BE_SENT)
      waiting = waiting.where(message_id: sent_as) if sent_as
      waiting.update_all(send_started_at: Time.current) == 1
    end

    # Still sent off, not taken back, and not taken by a job yet: Undo can take it back
    def can_be_taken_back?
      sending? && !draft? && send_started_at.nil?
    end

    def junk?
      folder == Account::JUNK && !trashed?
    end

    # Images load straight away from a trusted sender and in mail written here, never in junk: who
    # it says it is from is what spam lies about, and an image tells it the mail was read. For the
    # same reason mail that came in under your own address isn't your own, and mail written here
    # that carries another along waits with that one's images, unless it answers a trusted sender
    # (a forward in Sent doesn't say whose mail it was).
    def shows_images?
      return false if junk?
      return true if account.trusts?(from_address)
      return false unless draft? || folder == "Sent"

      !carries_another_mail? || account.trusts?((quoted_message || answered_message)&.from_address)
    end

    # Read and starred are the message's, whichever copy of it is changed: mail archived here
    # is also in the server's archive folder, which the sync keeps as a copy of its own
    def mark_as_read!
      change_flag!(:read, true)
      account.broadcast_unread_mail
    end

    def mark_as_unread!
      change_flag!(:read, false)
      account.broadcast_unread_mail
    end

    def toggle_starred!
      set_starred!(!starred)
    end

    def set_starred!(on)
      change_flag!(:starred, on)
    end

    def toggle_read!
      change_flag!(:read, !read)
    end

    def conversation
      return account.messages.where(id: id) if thread_id.blank?
      account.messages.in_thread(thread_id)
    end

    # Stable identifier for this conversation across archiving, moves, replies and resyncs
    def thread_key
      thread_id.presence || message_id
    end

    # Internal notes attached to this conversation (never emailed or synced to IMAP)
    def notes
      return Mails::Note.none if thread_key.blank?

      account.notes.where(thread_key: thread_key).chronological
    end

    # Labels (IMAP keywords) attached to this conversation
    def labels
      return Mails::Label.none if thread_key.blank?

      account.labels.active.where(thread_key: thread_key).alphabetical
    end

    # Conversation status imported from IMAP keywords when no Dobase note sets one
    def synced_status
      return nil if thread_key.blank?

      account.thread_statuses.active.find_by(thread_key: thread_key)&.status
    end

    # The conversation's status: set by the newest note that carries one (nil when cleared
    # with "none"); falls back to IMAP status keywords only when no note sets a status.
    def note_status
      Note.resolve_status(notes.with_status.last) { synced_status }
    end

    # The conversation as it reads: a message that is in several folders on the
    # server once, this message's copy for its own
    def conversation_without_copies(scope = conversation)
      messages = scope.to_a
      kept = messages.group_by(&:message_id).values.map { |copies| copies.find { |copy| copy == self } || copies.first }
      messages & kept
    end

    # Moving to a folder that already has a copy of the message leaves one copy there.
    # On the server the message gets a new UID in its new folder, and the next sync of that
    # folder finds it by its Message-ID. Until then it has no UID: with the old one that sync
    # would take it for mail gone from the folder, and remove it.
    def move_to_folder!(target_folder, on_server: true)
      source_folder, source_uid = folder || "INBOX", uid
      in_archive = account.archived_on_server?(self)
      archive_id = id_in_archive if in_archive
      earlier_id = message_id
      make_room_in(target_folder)
      update!(folder: target_folder, archived: false, trashed: false, uid: nil)
      return unless on_server

      if source_uid
        ImapSyncJob.perform_later(account.id, "move_to_folder", source_uid, source_folder, target_folder)
      elsif !in_archive && !draft? && earlier_id.present?
        # Moved here a moment ago (an undo puts it back), before a sync gave it its UID in
        # that folder: there it's found by its Message-ID
        ImapSyncJob.perform_later(account.id, "move_to_folder_by_message_id", nil, source_folder, target_folder, earlier_id)
      end
      # Archived here, the server has it in the archive folder, under another UID
      ImapSyncJob.perform_later(account.id, "move_to_folder_by_message_id", nil, account.archive_folder, target_folder, archive_id) if in_archive
    end

    # Made of what the server says of the mail, so every sync comes to the same one
    def id_of_its_own = own_id_with(id_on_server)

    # A sender's Message-ID can look like an ID of its own: it is one when it comes out the same
    def id_on_server
      real = message_id.sub(OWN_ID, "")
      real != message_id && own_id_with(real) == message_id ? real : message_id
    end

    # What finds mail archived here in the archive folder. Another mail with its Message-ID
    # can have that name there.
    def id_in_archive
      namesakes = account.messages.where(message_id: message_id).where.not(id: id)
      namesakes.any? { |other| !same_mail?(other) } ? id_of_its_own : message_id
    end

    # Whether a message with the same Message-ID is this mail in another folder. It isn't
    # always: mail without one is known by its UID, which every folder counts for itself,
    # and some senders use one twice. A draft has one of its own and changes while it's written.
    def same_mail?(other)
      return true if draft? || other.draft?
      return id_of_its_own == other.id_of_its_own if message_id != other.message_id

      plain_words == other.plain_words &&
        (sent_at == other.sent_at || (sent_at && other.sent_at && (sent_at - other.sent_at).abs < 1.minute))
    end

    # The sender and the subject by their plain letters and digits only. Mail that was fetched
    # long ago can have the others as an earlier version read them.
    def plain_words
      [ from_address, subject ].map { |text| text.to_s.b.gsub(/[^A-Za-z0-9]/n, "").force_encoding(Encoding::UTF_8) }
    end

    # The other way round: a folder that comes to be known as `folder` brings this mail along.
    # A copy of what is there goes, another mail stays under an ID of its own.
    def make_way_in(folder)
      others = namesakes_in(folder).to_a
      return if others.empty?
      return destroy if others.any? { |other| same_mail?(other) }

      update!(message_id: id_of_its_own)
    end

    # A name no other mail has, in a conversation of its own; its notes and labels go along
    def rename_apart!
      update!(message_id: "#{SecureRandom.uuid}@#{account.imap_host}", thread_id: nil)
    end

    # Into the server's trash, where Mails::Account#trash moves it on the server
    def move_to_trash!
      make_room_in(Account::TRASH)
      update!(folder: Account::TRASH, trashed: true, archived: false, uid: nil)
    end

    # What happened to the mail, for whoever listens from outside the browser (Event):
    # who it is from, what it is called and where it is, never what it says. A draft
    # is nobody's news, until it is thrown away (record_discarded).
    def record_event(kind, by: Current.user, **data)
      return if draft?

      Event.record("mail.#{kind}", tool: account.tool, record: self, user: by, from: from_address, from_name: from_name.presence,
        subject: subject, folder: folder, **data)
    end

    # Mail that went out: who it went to, and the mail it answers or forwards (as TOOL/ID,
    # which `dobase mail archive` takes), so that conversation can be filed after it.
    # `quoted` is the mail a draft quoted, which a forward is only known by.
    def record_sent(by: Current.user, quoted: nil)
      answered = answered_message || (quoted if in_reply_to.present?)
      about = { (in_reply_to.present? ? :in_reply_to : :forwards) => (answered || quoted)&.then { |mail| "#{account.tool_id}/#{mail.id}" } }
      record_event(:sent, by: by, to: to_addresses_list, **about)
    end

    # A draft thrown away without being sent: what it was called and who it was for.
    # Writing and saving one is no event.
    def record_discarded
      Event.record("mail.draft_discarded", tool: account.tool, record: self, subject: subject, to: to_addresses_list)
    end

    # The mail this one answers, when the account has it. Drafts written here keep
    # their Message-ID in angle brackets, synced mail without.
    def answered_message
      return if in_reply_to.blank?

      bare = in_reply_to.delete("<>").strip
      account.messages.not_draft.where(message_id: [ bare, "<#{bare}>" ]).where.not(id: id)
        .order(Arel.sql("CASE WHEN folder = 'Sent' THEN 1 ELSE 0 END")).first
    end

    def conversation_count
      conversation.count
    end

    def conversation_unread_count
      conversation.unread.count
    end

    def conversation_participants
      conversation.pluck(:from_address).uniq
    end

    def normalized_subject
      subject.to_s.gsub(/^(Re|Fwd|Fw):\s*/i, "").strip
    end

    def eml_filename
      base = normalized_subject.gsub(%r{[/\\:*?"<>|\x00-\x1f]}, " ").squish.gsub(/\A\.+|\.+\z/, "").first(80).strip
      base = "message-#{id}" if base.empty?
      "#{base}.eml"
    end

    # What a header has room for: a server may refuse a line of a thousand characters, and what
    # stands in a mail that came in is whatever its sender wrote
    MAX_REFERENCES = 20
    MAX_REFERENCE_LENGTH = 900

    def self.fits_a_header?(id) = id.ascii_only? && id.length <= MAX_REFERENCE_LENGTH

    # The References of a reply to this message: the messages before it, then this one (RFC 5322, 3.6.4)
    def reply_references
      before = (references.presence || in_reply_to).to_s.scan(/<[^<>\s]+>|[^<>\s]+/).select { |id| self.class.fits_a_header?(id) }
      # Where the conversation began, and the last of it
      before = [ before.first, *before.last(MAX_REFERENCES - 1) ] if before.size > MAX_REFERENCES
      [ *before, (id_on_server if self.class.fits_a_header?(id_on_server)) ].compact.join(" ")
    end

    def unsubscribe_target
      return if draft? || junk? || list_unsubscribe.blank?

      entries = list_unsubscribe.scan(/<([^>\r\n]+)>/).flatten.map(&:strip)
      https_url = nil
      mailto = nil

      entries.each do |entry|
        uri = begin
          URI.parse(entry)
        rescue URI::Error
          nil
        end

        if uri.is_a?(URI::HTTPS) && uri.host.present?
          https_url ||= uri.to_s
        elsif uri.is_a?(URI::MailTo) && mailto.nil?
          mailto = parse_unsubscribe_mailto(uri)
        end
      end

      return { type: :https, url: https_url } if https_url
      mailto
    end

    private

    # The pictures of the text as it shows, not those a comment or a script in it names
    def shown_content_ids
      return [] unless body_html.to_s.match?(CONTENT_ID_URL) && attachments.any?

      ReadableHtml.new(body_html).to_s.scan(CONTENT_ID_URL).map { |url| content_id_of(url) }.uniq
    end

    # What another mail program sent says it only by what is in it. A mail that answers one
    # counts, since not every program marks what it quotes (Outlook doesn't).
    def carries_another_mail?
      quoted_message_id.present? || in_reply_to.present? || body_html.to_s.match?(QUOTES_ANOTHER)
    end

    def parse_unsubscribe_mailto(uri)
      address = URI.decode_www_form_component(uri.to.to_s).strip
      return unless address.match?(URI::MailTo::EMAIL_REGEXP)

      headers = uri.headers.each_with_object({}) do |(key, value), hash|
        next if key.blank?
        hash[key.downcase] ||= URI.decode_www_form_component(value.to_s)
      end
      body_text = headers["body"].presence
      body_html = body_text ? "<p>#{ERB::Util.html_escape(body_text).gsub(/\r?\n/, "<br>")}</p>" : nil

      { type: :mailto, to: address, subject: headers["subject"].presence, body: body_html }
    rescue ArgumentError
      nil
    end

    def content_id_of(url)
      CGI.unescapeURIComponent(CGI.unescapeHTML(url[4..])).downcase
    end

    def change_flag!(flag, on)
      update!(flag => on)
      copies.update_all(flag => on)
      sync_flag_to_imap(flag, on)
    end

    # The same mail in another folder here (the archive's copy of mail archived here, or the
    # other way round)
    def copies
      return account.messages.none if message_id.blank?
      account.messages.where(message_id: message_id).where.not(id: id)
    end

    # Mail archived here keeps the UID it had in its old folder, where the server has it no
    # longer: in the archive folder it's found by its Message-ID
    def sync_flag_to_imap(flag, on)
      return unless account.present?

      if account.archived_on_server?(self)
        ImapSyncJob.perform_later(account.id, "set_flag_by_message_id", nil, account.archive_folder, IMAP_FLAGS.fetch(flag), on, id_in_archive)
      elsif uid.present? && flag == :read
        ImapSyncJob.perform_later(account.id, "mark_as_#{on ? 'read' : 'unread'}", uid, folder || "INBOX")
      elsif uid.present?
        ImapSyncJob.perform_later(account.id, "set_starred", uid, folder || "INBOX", on)
      end
    end

    # A folder has one message with a given Message-ID. A copy of this mail makes way for it;
    # for another mail this one goes on under an ID of its own, so that neither is lost.
    def make_room_in(target_folder)
      same, others = namesakes_in(target_folder).partition { |other| same_mail?(other) }
      same.each(&:destroy)
      self.message_id = id_of_its_own if others.any? { |other| other.message_id == message_id }
    end

    def namesakes_in(folder)
      account.messages.where(folder: folder, message_id: [ message_id, id_on_server, id_of_its_own ].uniq).where.not(id: id)
    end

    def own_id_with(real)
      named = real.delete("<>").force_encoding(Encoding::UTF_8).scrub
      "#{Digest::SHA256.hexdigest(JSON.generate([ named, *plain_words, sent_at&.to_i ])).first(32)}+#{real}"
    end

    def set_thread_id
      return if thread_id.present?

      # Try in_reply_to parent first
      if in_reply_to.present?
        parent = account.messages.find_by(message_id: in_reply_to)
        if parent&.thread_id.present?
          self.thread_id = parent.thread_id
          return
        end
      end

      # Check references chain (first match wins, first ref is the thread root)
      if self.references.present?
        ref_ids = self.references.to_s.split(/\s+/)
        ref_ids.each do |ref_id|
          parent = account.messages.find_by(message_id: ref_id)
          if parent&.thread_id.present?
            self.thread_id = parent.thread_id
            return
          end
        end
        self.thread_id = ref_ids.first
        return
      end

      # No references — use in_reply_to as thread anchor
      if in_reply_to.present?
        self.thread_id = in_reply_to
        return
      end

      # No threading headers — use own message_id so replies referencing it will match
      self.thread_id = message_id.presence || Digest::MD5.hexdigest("#{mail_account_id}:#{normalized_subject.downcase}")
    end

    # When a resync recomputes a message's thread_key (e.g. a reply that arrived before its
    # parent is later linked to the root thread), move its notes, labels and synced status
    # along — unless another message of the account still uses the old key (which would split
    # that conversation's metadata).
    def follow_thread_key_change
      old_thread_id = saved_change_to_thread_id? ? thread_id_before_last_save : thread_id
      old_message_id = saved_change_to_message_id? ? message_id_before_last_save : message_id
      old_key = old_thread_id.presence || old_message_id
      new_key = thread_key
      return if old_key.blank? || new_key.blank? || old_key == new_key

      has_notes = account.notes.where(thread_key: old_key).exists?
      has_labels = account.labels.where(thread_key: old_key).exists?
      has_thread_status = account.thread_statuses.where(thread_key: old_key).exists?
      return unless has_notes || has_labels || has_thread_status

      still_used = account.messages
        .where(thread_id: old_key)
        .or(account.messages.where(thread_id: [ nil, "" ], message_id: old_key))
        .exists?
      return if still_used

      account.notes.where(thread_key: old_key).update_all(thread_key: new_key) if has_notes
      move_labels_to_thread_key(old_key, new_key) if has_labels
      move_thread_status_to_thread_key(old_key, new_key) if has_thread_status
    end

    def move_labels_to_thread_key(old_key, new_key)
      existing = account.labels.where(thread_key: new_key).to_a
      if existing.empty?
        account.labels.where(thread_key: old_key).update_all(thread_key: new_key)
        return
      end

      existing_names = existing.map { |label| label.name.downcase }.to_set
      existing_atoms = existing.filter_map { |label| label.imap_atom&.downcase }.to_set

      account.labels.where(thread_key: old_key).find_each do |label|
        atom = label.imap_atom&.downcase
        if existing_names.include?(label.name.downcase) || (atom && existing_atoms.include?(atom))
          label.delete
        else
          label.update_column(:thread_key, new_key)
          existing_names.add(label.name.downcase)
          existing_atoms.add(atom) if atom
        end
      end
    end

    def move_thread_status_to_thread_key(old_key, new_key)
      old_record = account.thread_statuses.find_by(thread_key: old_key)
      return unless old_record

      existing = account.thread_statuses.find_by(thread_key: new_key)
      has_note_status = account.notes.where(thread_key: new_key).with_status.exists?

      if existing
        merged_removed = (Array(existing.removed_statuses) + Array(old_record.removed_statuses)).uniq
        existing.update_column(:removed_statuses, merged_removed) if merged_removed != existing.removed_statuses
        old_record.delete
      elsif has_note_status
        if old_record.removed_statuses.present?
          old_record.update_columns(thread_key: new_key, status: nil)
        else
          old_record.delete
        end
      else
        old_record.update_column(:thread_key, new_key)
      end
    end
  end
end
