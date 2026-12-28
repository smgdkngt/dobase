# frozen_string_literal: true

module Mails
  class Account < ApplicationRecord
    include EncryptedPassword

    self.table_name = "mail_accounts"

    belongs_to :tool
    has_many :messages, class_name: "Mails::Message", foreign_key: "mail_account_id", dependent: :destroy
    has_many :attachments, through: :messages
    has_many :contacts, class_name: "Mails::Contact", foreign_key: "mail_account_id", dependent: :destroy
    has_many :trusted_senders, class_name: "Mails::TrustedSender", foreign_key: "mail_account_id", dependent: :delete_all
    has_many :notes, class_name: "Mails::Note", foreign_key: "mail_account_id", dependent: :delete_all
    has_many :labels, class_name: "Mails::Label", foreign_key: "mail_account_id", dependent: :delete_all
    has_many :thread_statuses, class_name: "Mails::ThreadStatus", foreign_key: "mail_account_id", dependent: :delete_all

    validates :email_address, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP, allow_blank: true }
    validates :imap_host, presence: true
    validates :smtp_host, presence: true
    validates :username, presence: true
    validates :encrypted_password, presence: true

    SMTP_AUTH_METHODS = %w[plain login cram_md5].freeze

    validates :smtp_auth, inclusion: { in: SMTP_AUTH_METHODS }
    validate :password_typed_for_new_server, on: :update
    before_update :number_mailbox_anew, if: -> { imap_host_changed? || username_changed? }

    AUTHENTICATION_FAILED = "The mail server didn't accept the username or password"
    # Changing these is worth another try after the server turned the login down
    CONNECTION_SETTINGS = %w[imap_host imap_port imap_ssl username encrypted_password].freeze
    # Where the password is sent and how: changing one of these asks for it again (EncryptedPassword)
    PASSWORD_GOES_TO = %w[imap_host imap_port imap_ssl smtp_host smtp_port smtp_tls username].freeze

    # The folders the mail page has views of. A second spam folder beside the server's junk
    # folder (Roundcube's "INBOX.Junk" beside a filter's "INBOX.spam") is one of the account's own.
    BUILT_IN_FOLDERS = %w[INBOX Sent Drafts Trash Junk].freeze
    SYSTEM_FOLDERS = %w[inbox sent drafts trash junk archive].freeze
    # The server's trash, whatever the server calls it ("Deleted Messages", "[Gmail]/Trash", ...)
    TRASH = "Trash"
    # The server's folder for junk mail, whatever the server calls it ("Spam", "INBOX.spam", "[Gmail]/Spam", ...)
    JUNK = "Junk"
    # What the mail page lists itself, before the account's own folders. Junk only for an account whose server has it (#views).
    VIEWS = %w[inbox drafts starred sent archive junk trash].freeze

    # The UIDVALIDITY each folder's UIDs were given under, by the folder's name here:
    # { "INBOX" => 1700000001 }. A folder without one hasn't been synced since this is kept.
    serialize :uid_validities, type: Hash, coder: JSON
    # No folder says this one (RFC 9051: it isn't zero), so a folder kept with it is numbered anew at its next sync
    NO_UID_VALIDITY = 0

    def remember_uid_validity(folder, validity) = change_uid_validities { |kept| kept.merge(folder => validity) }

    # Its UIDs stay what they are under another name
    def folder_renamed(from, to)
      change_uid_validities { |kept| kept.key?(from) ? kept.except(from).merge(to => kept[from]) : kept }
    end

    def views
      junk_folder? ? VIEWS : VIEWS - [ "junk" ]
    end

    def trusts?(address) = address.present? && trusted_senders.exists?(email_address: address)

    def custom_folders
      return [] if synced_folders.blank?
      excluded = BUILT_IN_FOLDERS + [ archive_folder.presence ].compact
      JSON.parse(synced_folders).reject { |f| f.in?(excluded) }
    rescue JSON::ParserError
      []
    end

    def system_folder?(folder)
      name = folder.to_s.strip
      return true if name.blank?

      candidates = [ name, folder_without_prefix(name), name.delete_prefix(folder_prefix.to_s) ].map(&:downcase)
      reserved = SYSTEM_FOLDERS + [ archive_folder.presence&.downcase ].compact
      candidates.any? { |candidate| candidate.in?(reserved) }
    end

    def manageable_custom_folders
      custom_folders.reject { |folder| system_folder?(folder) }
    end

    def manageable_custom_folder?(folder)
      folder.present? && manageable_custom_folders.include?(folder)
    end

    # The folder to move mail to, by the name the server has for it: the inbox, sent mail or
    # one of the account's own folders. Nil for a folder the server doesn't have.
    def folder_to_move_to(name)
      folders = [ "INBOX", "Sent", *custom_folders ]
      folders.find { |folder| folder == name.to_s } || folders.find { |folder| folder == name.to_s.strip } || custom_folder_shown_as(name)
    end

    # Some servers keep every folder inside the inbox: "INBOX.Receipts". That prefix
    # (`folder_prefix`, which the sync learns from the server) says nothing, so the folder
    # shows as Receipts. It keeps its whole name where that would read as another folder:
    # one the mail page has itself, or one the server has under the short name too.
    def folder_without_prefix(folder)
      folder = folder.to_s
      return folder if folder_prefix.blank? || !folder.start_with?(folder_prefix)

      name = folder.delete_prefix(folder_prefix)
      name.blank? || name.downcase.in?(VIEWS) || name.in?(server_folders) ? folder : name
    end

    # One of the account's own folders by the name it shows under
    def custom_folder_shown_as(name)
      name = name.to_s.strip
      custom_folders.find { |folder| folder != name && folder_without_prefix(folder) == name } if name.present?
    end

    # The folders synced besides the inbox and sent mail: the account's own, the archive
    # and trash, where other mail programs archive and delete to as well, and junk, where
    # the server puts mail it takes for spam (which can be mail someone was waiting for)
    def other_folders_to_sync
      [ *custom_folders, archive_folder.presence, JUNK, TRASH ].compact.uniq.select { |folder| folder.in?(server_folders) }
    end

    def server_folders
      JSON.parse(synced_folders.presence || "[]")
    rescue JSON::ParserError
      []
    end

    def server_trash?
      TRASH.in?(server_folders)
    end

    def junk_folder?
      JUNK.in?(server_folders)
    end

    # Whether the IMAP server keeps custom keywords (PERMANENTFLAGS includes \*).
    # Nil means we haven't seen PERMANENTFLAGS yet, so we try syncing until told otherwise.
    def syncs_keywords?
      supports_keywords != false
    end

    def keywords_local_only?
      supports_keywords == false
    end

    def messages_in_thread(thread_key)
      return messages.none if thread_key.blank?

      messages.where(thread_id: thread_key).or(messages.where(thread_id: nil, message_id: thread_key))
    end

    def add_label(message, name)
      cleaned = name.to_s.squish
      thread_key = message.thread_key
      atom = Mails::Label.to_imap_atom(cleaned)

      matching = labels.where(thread_key: thread_key).select do |label|
        label.name.casecmp?(cleaned) || (atom.present? && label.imap_atom&.casecmp?(atom))
      end

      if (active = matching.find { |label| label.removed_at.nil? })
        return active
      end

      if (tombstone = matching.first)
        tombstone.update!(name: cleaned, removed_at: nil)
        matching.drop(1).each(&:destroy!)
        sync_thread_keywords(thread_key, add: [ tombstone.imap_atom ])
        return tombstone
      end

      label = labels.create!(thread_key: thread_key, name: cleaned)
      sync_thread_keywords(thread_key, add: [ label.imap_atom ])
      label
    rescue ActiveRecord::RecordNotUnique
      existing = labels.where(thread_key: thread_key).find do |candidate|
        candidate.name.casecmp?(cleaned) || (atom.present? && candidate.imap_atom&.casecmp?(atom))
      end
      raise unless existing

      if existing.removed_at.present?
        existing.update!(removed_at: nil)
        sync_thread_keywords(thread_key, add: [ existing.imap_atom ])
      end
      existing
    end

    def remove_label(message, name)
      cleaned = name.to_s.squish
      return nil if cleaned.blank?

      thread_key = message.thread_key
      atom = Mails::Label.to_imap_atom(cleaned)
      label = labels.active.where(thread_key: thread_key).find do |candidate|
        candidate.name.casecmp?(cleaned) || (atom.present? && candidate.imap_atom&.casecmp?(atom))
      end
      return nil unless label

      label_atom = label.imap_atom
      if syncs_keywords?
        label.update!(removed_at: Time.current)
        sync_thread_keywords(thread_key, remove: [ label_atom ])
      else
        label.destroy!
      end
      label
    end

    # Syncs IMAP keywords (labels or status keywords) on every non-draft message of a conversation
    # in a single job (one IMAP connection, grouping UIDs and Message-IDs per folder).
    # Skips the server completely when PERMANENTFLAGS lacked \*.
    def sync_thread_keywords(thread_key, add: [], remove: [])
      return if keywords_local_only?

      add_atoms = Array(add).compact_blank.uniq
      remove_atoms = Array(remove).compact_blank.uniq
      return if add_atoms.empty? && remove_atoms.empty?

      targets = messages_in_thread(thread_key).not_draft.to_a
      return if targets.empty?

      by_folder = {}
      targets.each do |msg|
        if archived_on_server?(msg)
          next if msg.message_id.blank?

          entry = (by_folder[archive_folder] ||= { "uids" => [], "message_ids" => [] })
          entry["message_ids"] << msg.id_in_archive
        else
          folder = msg.folder || "INBOX"
          if msg.uid.present?
            entry = (by_folder[folder] ||= { "uids" => [], "message_ids" => [] })
            entry["uids"] << msg.uid
          elsif msg.message_id.present?
            entry = (by_folder[folder] ||= { "uids" => [], "message_ids" => [] })
            entry["message_ids"] << msg.message_id
          end
        end
      end

      by_folder.each_value do |entry|
        entry["uids"].uniq!
        entry["message_ids"].uniq!
      end
      by_folder.delete_if { |_, entry| entry["uids"].empty? && entry["message_ids"].empty? }
      return if by_folder.empty?

      ActiveRecord.after_all_transactions_commit do
        ImapSyncJob.perform_later(id, "update_thread_keywords", nil, nil, by_folder, add_atoms, remove_atoms)
      end
    end

    # Archived mail as the Archive lists it: mail archived here, and the mail in the server's
    # archive folder, where other mail programs archive to (and where the sync finds the mail
    # archived here once the server has moved it)
    def archived_messages
      archived = messages.not_trashed.not_draft.where(archived: true)
      archive_folder.present? ? archived.or(messages.not_trashed.not_draft.where(folder: archive_folder)) : archived
    end

    def messages_in(folder)
      resolved = custom_folder_shown_as(folder) || folder
      case resolved
      when "sent"    then messages.sent.not_archived
      when "starred" then messages.starred
      when "trash"   then messages.trashed
      when "junk"    then messages.junk
      when "drafts"  then messages.drafts
      when "archive" then archived_messages
      when "inbox"   then messages.inbox.not_archived
      else                messages.where(folder: resolved).not_archived.not_trashed.not_draft
      end
    end

    def search_messages(query, in_folder: "all")
      scope = in_folder.blank? || in_folder == "all" ? messages.not_trashed.not_draft.where.not(folder: JUNK) : messages_in(in_folder)
      scope.search(query)
    end

    THREAD_SLICE = 500

    # Every message id that a select-all action acts on: either all messages in a
    # folder, or every message matching a search plus (when expand_conversations is
    # true, matching single-page bulk behaviour) the rest of each matching
    # conversation in its view. Limited to ids up to max_id when given so mail
    # arriving after the click is left alone.
    def select_all_message_ids(folder: nil, query: nil, in_folder: nil, expand_conversations: true, max_id: nil)
      if query.present?
        parsed = query.is_a?(SearchQuery) ? query : SearchQuery.parse(query)
        return [] if parsed.empty?

        effective_in = in_folder.presence || "all"
        scope = search_messages(parsed, in_folder: effective_in)
        scope = scope.where(id: ..max_id) if max_id
        return scope.pluck(:id) unless expand_conversations

        expand_search_conversations(scope, in_folder: effective_in, max_id: max_id)
      else
        return [] if folder.blank? || folder == "all"

        scope = messages_in(folder)
        scope = scope.where(id: ..max_id) if max_id
        scope.pluck(:id)
      end
    end

    # The view of the mail page a message is listed in: one of VIEWS, or the account's own folder
    def view_of(message)
      if message.trashed? then "trash"
      elsif message.draft? then "drafts"
      elsif message.archived? || in_archive_folder?(message) then "archive"
      elsif message.folder == JUNK then "junk"
      elsif message.folder == "Sent" then "sent"
      elsif message.folder.blank? || message.folder == "INBOX" then "inbox"
      else message.folder
      end
    end

    def in_archive_folder?(message)
      archive_folder.present? && message.folder == archive_folder
    end

    # Mail archived here keeps the folder it was archived from and the UID it had there, while
    # the server has it in the archive folder under another UID. There it's found by its Message-ID.
    def archived_on_server?(message)
      archive_folder.present? && message.archived? && message.folder != archive_folder
    end

    # What is done to mail here is done in these methods, each of which also says so
    # to whoever listens (Mails::Message#record_event): no controller writes an event.

    # Archived mail leaves its folder's list. A server with an archive folder gets it
    # there; mail that is in that folder is archived already.
    def archive(messages)
      targets = messages.reject { |message| message.archived? || in_archive_folder?(message) }
      on_server = uids_by_folder(targets)
      by_message_id = without_uid_by_folder(targets)

      targets.each do |message|
        message.update!(archived: true)
        message.record_event(:archived)
      end

      ActiveRecord.after_all_transactions_commit do
        if archive_folder.present?
          on_server.each { |folder, uids| ImapSyncJob.perform_later(id, "move_to_folder", uids, folder, archive_folder) }
          by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, folder, archive_folder, message_id) }
        else
          on_server.each { |folder, uids| ImapSyncJob.perform_later(id, "mark_as_read", uids, folder) }
          by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "set_flag_by_message_id", nil, folder, "Seen", true, message_id) }
        end
      end
      targets
    end

    # Mail archived here goes back to the folder it was archived from. Mail another mail
    # program archived is only known as mail in the archive folder, and goes to the inbox.
    # Mail archived here is in that folder too once it has synced: that copy leaves with
    # the mail itself.
    def unarchive(messages)
      in_archive_folder, archived_here = messages.partition { |message| in_archive_folder?(message) }
      archived_here = archived_here.select(&:archived?)
      unread_on_server = archive_folder.blank? ? uids_by_folder(archived_here) : {}
      unread_by_message_id = archive_folder.blank? ? without_uid_by_folder(archived_here) : []

      archived_here.each do |message|
        message.update!(archived: false)
        unarchive_on_server(message) if archive_folder.present?
        message.record_event(:unarchived)
      end
      ActiveRecord.after_all_transactions_commit do
        unread_on_server.each { |folder, uids| ImapSyncJob.perform_later(id, "mark_as_unread", uids, folder) }
        unread_by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "set_flag_by_message_id", nil, folder, "Seen", false, message_id) }
      end

      to_move = []
      in_archive_folder.each do |message|
        if archived_here.any? { |other| other.message_id == message.message_id && other.same_mail?(message) }
          message.destroy
        else
          to_move << message
        end
      end
      if to_move.any?
        move_uids = uids_by_folder(to_move)
        move_by_message_id = without_uid_by_folder(to_move)
        to_move.each do |message|
          was_in = message.folder
          message.move_to_folder!("INBOX", on_server: false)
          message.record_event(:unarchived, moved_from: was_in)
        end
        ActiveRecord.after_all_transactions_commit do
          move_uids.each { |folder, uids| ImapSyncJob.perform_later(id, "move_to_folder", uids, folder, "INBOX") }
          move_by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, folder, "INBOX", message_id) }
        end
      end
      archived_here + to_move
    end

    # Junk goes to the server's junk folder, and mail that isn't junk back to the inbox, as
    # in other mail programs: the server's filter learns from what is moved in and out.
    def mark_as_junk(messages)
      move(messages.reject(&:junk?), JUNK)
    end

    def not_junk(messages)
      move(messages.select(&:junk?), "INBOX")
    end

    def move(messages, target_folder)
      on_server = uids_by_folder(messages)
      by_message_id = without_uid_by_folder(messages.reject { |message| archived_on_server?(message) })
      archived = messages.select { |message| archived_on_server?(message) }.map(&:id_in_archive)

      moved = Hash.new { |hash, message_id| hash[message_id] = [] }
      messages.each do |message|
        # Of a message with a copy in several folders the first one stays: moved after it, a
        # second would take the first for the copy that was there, and both would be gone
        earlier = moved[message.id_on_server]
        next self.messages.where(id: message.id).destroy_all if earlier.any? { |other| other.same_mail?(message) }

        earlier << message
        was_in = message.folder
        message.move_to_folder!(target_folder, on_server: false)
        message.record_event(:moved, moved_from: was_in)
      end

      on_server.each { |folder, uids| ImapSyncJob.perform_later(id, "move_to_folder", uids, folder, target_folder) }
      by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, folder, target_folder, message_id) }
      archived.each { |message_id| ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, archive_folder, target_folder, message_id) }
      messages
    end

    def set_read(messages, read)
      set_flag(messages, :read, read)
    end

    def set_starred(messages, starred)
      set_flag(messages, :starred, starred)
    end

    # Trashed mail goes to the server's trash, as in other mail programs, so it can be restored
    # there too. A server without a trash deletes it, and it's only kept here for 30 days.
    def trash(messages)
      messages = messages.reject(&:trashed?)
      was_in = messages.to_h { |message| [ message.id, message.folder ] }
      on_server = uids_by_folder(messages)
      by_message_id = without_uid_by_folder(messages.reject { |message| archived_on_server?(message) })
      archived = messages.select { |message| archived_on_server?(message) }.map(&:id_in_archive)

      if server_trash?
        messages.each(&:move_to_trash!)
        on_server.each { |folder, uids| ImapSyncJob.perform_later(id, "move_to_folder", uids, folder, TRASH) }
        by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, folder, TRASH, message_id) }
        archived.each { |message_id| ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, archive_folder, TRASH, message_id) }
      else
        messages.each { |message| message.update!(trashed: true, archived: false) }
        on_server.each { |folder, uids| ImapSyncJob.perform_later(id, "delete_message", uids, folder) }
        by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "delete_message_by_message_id", nil, folder, message_id) }
        archived.each { |message_id| ImapSyncJob.perform_later(id, "delete_message_by_message_id", nil, archive_folder, message_id) }
      end
      messages.each { |message| message.draft? ? message.record_discarded : message.record_event(:deleted, moved_from: was_in[message.id]) }
      messages
    end

    def forget_folder(folder, by: nil, batch_size: 200)
      forgotten = 0
      Event.signal_once do
        messages.where(folder: folder).in_batches(of: batch_size) do |batch|
          batch.each do |message|
            message.destroy
            message.record_event(:deleted, by: by) unless message.trashed?
            forgotten += 1
          end
        end
      end
      forgotten
    end

    # A draft thrown away for good at once, from here and from the server's Drafts
    def discard(draft)
      ImapSyncJob.perform_later(id, "delete_draft", draft.uid, "Drafts", draft.message_id) if draft.uid
      draft.destroy
      draft.record_discarded
    end

    # Mail in the server's trash goes back to the inbox, a draft to the drafts, or to the
    # folder `folders` names for it (by id: an undo puts it back where it was). Mail deleted
    # on the server before (it had no trash) can only come back here.
    def restore(messages, folders: {})
      messages.select(&:trashed?).each do |message|
        if message.folder == TRASH
          folder = folders[message.id] || (message.draft? ? "Drafts" : "INBOX")
          # The trash gave it a new UID, so it's found by its Message-ID; the inbox's next sync gives it its UID there
          ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, TRASH, folder, message.message_id)
          message.move_to_folder!(folder, on_server: false)
        else
          # Its UID went with it on the server: with that UID the folder's next sync would take
          # it for mail gone from the folder, and remove it. A server that still has it gives it its UID again.
          message.update!(trashed: false, uid: nil)
        end
        message.record_event(:moved, moved_from: TRASH)
      end
    end

    def delete_for_good(messages)
      messages = messages.select(&:trashed?)
      uids_by_folder(messages).each { |folder, uids| ImapSyncJob.perform_later(id, "delete_message", uids, folder) }
      # Just trashed, and not synced since: found in the server's trash by its Message-ID
      messages.select { |message| message.folder == TRASH && message.uid.blank? }.each do |message|
        ImapSyncJob.perform_later(id, "delete_message_by_message_id", nil, TRASH, message.message_id)
      end
      messages.each(&:destroy)
    end

    # The last sync was turned down for the username or password (EncryptedPassword#waiting_after_refused_login?)
    def authentication_failed?
      sync_error? && sync_error == AUTHENTICATION_FAILED
    end

    # A full sync got through the inbox and no further. Syncs of only the inbox go well in
    # between and say so (mark_synced!), so since when it goes on is kept apart from that.
    def sync_broke_off!(error)
      Rails.cache.write(broken_off_key, { since: broken_off&.fetch(:since) || Time.current, at: Time.current, error: error }, expires_in: 30.days)
    end

    def sync_finished!
      Rails.cache.delete(broken_off_key) if broken_off
    end

    def sync_stopped?
      super || (broken_off.present? && broken_off[:since] <= broken_off[:at] - HICCUP)
    end

    def behind_since = [ super, broken_off&.fetch(:since) ].compact.min
    def behind_because = super || broken_off&.fetch(:error)

    # The installed app's icon counts unread mail, on every page each of the tool's people has open
    def broadcast_unread_mail
      tool.users.each do |user|
        ActionCable.server.broadcast("notifications:#{user.id}", { type: "unread_mail", count: user.unread_mail_count })
      end
    end

    # A draft written from here: it's saved in the server's Drafts folder by SyncDraftJob
    def new_draft(**attributes)
      messages.new(draft: true, message_id: "<draft-#{SecureRandom.uuid}@local>", folder: "Drafts",
        from_address: email_address, from_name: display_name, read: true, sent_at: Time.current, **attributes)
    end

    # What a new message starts with in the editor: an empty line to write on, then the
    # signature as it was typed in the settings (plain text, its lines kept). Nil without one.
    def compose_start_html
      return if signature.blank?

      lines = signature.strip.lines.map { |line| ERB::Util.html_escape(line.chomp) }
      "<p></p><p>#{lines.join("<br>")}</p>"
    end

    def record_contact(email, name = nil)
      contact = contacts.find_or_initialize_by(email_address: email.downcase.strip)
      contact.name = name if name.present?
      contact.times_contacted = (contact.times_contacted || 0) + 1
      contact.last_contacted_at = Time.current
      contact.save!
      contact
    end

    # The names its people are known by here, by address: the one they were written to
    # with, else the one they sign their own mail with
    def names_for(addresses)
      addresses = addresses.map { |address| address.to_s.downcase }.uniq
      return {} if addresses.empty?

      known = contacts.where(email_address: addresses).where.not(name: [ nil, "" ]).pluck(:email_address, :name).to_h
      remaining = addresses - known.keys
      return known if remaining.empty?

      signed = messages.where("LOWER(from_address) IN (?)", remaining).where.not(from_name: [ nil, "" ])
        .order(:sent_at).pluck(Arel.sql("LOWER(from_address)"), :from_name).to_h
      known = signed.merge(known)
      remaining = addresses - known.keys
      return known if remaining.empty?

      recipient_names_for(remaining).merge(known)
    end

    # The same for a conversation that is being read, from what is at hand. names_for reads
    # all of the account's mail for how people sign, which opening a mail can't wait for
    # (a tenth of a second on 25,000 messages): here that is how they sign in the
    # conversation itself, last of all, and the account's own name.
    def names_in(conversation)
      mentioned = conversation.each_with_object({}) { |message, names| names.merge!(message.recipient_names_hash) }
      signed = conversation.select { |message| message.from_name.present? }
        .to_h { |message| [ message.from_address.to_s.downcase, message.from_name ] }
      addresses = (conversation.flat_map(&:recipient_addresses).map { |entry| (entry.to_s.include?("<") ? Recipient.from(entry.to_s).address : entry.to_s).downcase } + mentioned.keys).uniq
      mentioned.merge({ email_address.downcase => display_name }.compact_blank)
        .merge(signed)
        .merge(contacts.where(email_address: addresses).where.not(name: [ nil, "" ]).pluck(:email_address, :name).to_h)
    end

    # A name someone is written to with is kept for the next time; who has one keeps it
    def remember_names(recipients)
      recipients.select { |recipient| recipient.name.present? && recipient.valid? }.each do |recipient|
        contact = contacts.find_or_initialize_by(email_address: recipient.address.downcase)
        contact.update!(name: recipient.name) if contact.name.blank?
      end
    end

    private

    def broken_off = Rails.cache.read(broken_off_key)
    def broken_off_key = [ "mail-sync-broken-off", id ]

    # Another mailbox can say the same UIDVALIDITY as the one before, where its numbers are other mail's
    def number_mailbox_anew
      self.uid_validities = messages.distinct.pluck(:folder).compact.index_with(NO_UID_VALIDITY)
    end

    # On what is kept now: another sync of the account may have written another folder's meanwhile
    def change_uid_validities
      transaction do
        update_column(:uid_validities, yield(self.class.where(id: id).pick(:uid_validities) || {}))
      end
    end

    def recipient_names_for(addresses)
      messages.where.not(recipient_names: nil)
        .joins("JOIN json_each(CASE WHEN json_valid(mail_messages.recipient_names) THEN mail_messages.recipient_names ELSE '{}' END) AS named")
        .where("named.type = 'text' AND LOWER(named.key) IN (?) AND TRIM(named.value) != '' AND LOWER(TRIM(named.value)) != LOWER(named.key)", addresses)
        .order(:sent_at)
        .pluck(Arel.sql("LOWER(named.key)"), Arel.sql("TRIM(named.value)"))
        .to_h
    end

    def unarchive_on_server(message)
      return unless message.uid.present? || (!message.draft? && message.message_id.present?)

      # Archiving moved the message, which gave it a new UID in the archive folder. The UID we
      # have can be another message's there, so it's moved back to the folder it was archived
      # from by its Message-ID, and the next sync gives it its new UID there.
      folder = message.folder || "INBOX"
      message_id = message.id_in_archive
      message.update!(uid: nil) if message.uid.present?
      ActiveRecord.after_all_transactions_commit do
        ImapSyncJob.perform_later(id, "move_to_folder_by_message_id", nil, archive_folder, folder, message_id)
      end
    end

    def set_flag(messages, flag, on)
      targets = messages.reject { |message| message.public_send(flag) == on }
      return [] if targets.empty?

      archived, regular = targets.partition { |message| archived_on_server?(message) }
      on_server = uids_by_folder(regular)
      by_message_id = without_uid_by_folder(regular)
      imap_flag = Mails::Message::IMAP_FLAGS.fetch(flag)

      target_ids = targets.map(&:id)
      message_ids = targets.filter_map(&:message_id).uniq
      self.messages.where(id: target_ids).update_all(flag => on)
      self.messages.where(message_id: message_ids).where(flag => !on).update_all(flag => on) if message_ids.any?

      on_server.each do |folder, uids|
        if flag == :read
          ImapSyncJob.perform_later(id, on ? "mark_as_read" : "mark_as_unread", uids, folder)
        else
          ImapSyncJob.perform_later(id, "set_starred", uids, folder, on)
        end
      end
      archived.each { |message| ImapSyncJob.perform_later(id, "set_flag_by_message_id", nil, archive_folder, imap_flag, on, message.id_in_archive) }
      by_message_id.each { |folder, message_id| ImapSyncJob.perform_later(id, "set_flag_by_message_id", nil, folder, imap_flag, on, message_id) }
      targets
    end

    def expand_search_conversations(scope, in_folder:, max_id: nil)
      if in_folder == "all"
        rows = scope.pluck(:id, :thread_id, :folder, :trashed, :draft, :archived)
        ids = rows.map(&:first)
        by_view = rows.group_by do |_, _, msg_folder, trashed, draft, archived|
          view_of(Mails::Message.new(folder: msg_folder, trashed: trashed, draft: draft, archived: archived))
        end
        by_view.each do |view, view_rows|
          thread_ids = view_rows.filter_map(&:second).uniq
          view_scope = messages_in(view)
          view_scope = view_scope.where(id: ..max_id) if max_id
          thread_ids.each_slice(THREAD_SLICE) do |slice|
            ids.concat(view_scope.where(thread_id: slice).pluck(:id))
          end
        end
        ids.uniq
      else
        rows = scope.pluck(:id, :thread_id)
        ids = rows.map(&:first)
        thread_ids = rows.filter_map(&:second).uniq
        view_scope = messages_in(in_folder)
        view_scope = view_scope.where(id: ..max_id) if max_id
        thread_ids.each_slice(THREAD_SLICE) do |slice|
          ids.concat(view_scope.where(thread_id: slice).pluck(:id))
        end
        ids.uniq
      end
    end

    def uids_by_folder(messages)
      messages.select { |message| message.uid.present? }.group_by { |message| message.folder || "INBOX" }.transform_values { |in_folder| in_folder.map(&:uid) }
    end

    def without_uid_by_folder(messages)
      messages.filter_map do |message|
        next if message.uid.present? || message.draft? || message.message_id.blank?
        [ message.folder || "INBOX", message.message_id ]
      end
    end

    def encryption_salt
      "mail account password"
    end
  end
end
