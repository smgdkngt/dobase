# frozen_string_literal: true

module Mails
  # What one run of the mail sync saw happen on the server, written down as events
  # (Event) once the run is over: mail that came in, and mail another mail program
  # moved, archived or deleted.
  #
  # The sync itself only sees rows come and go, which is not the same thing:
  #
  # - A new row is not new mail. A folder's first sync brings its old mail, a big
  #   folder fills in over several runs, and mail imported by another program is
  #   as old as it says. Mail has come in when its folder gave it a higher number
  #   (UID) than any it had, and the server took it in since the last sync.
  # - Mail moved elsewhere is a row gone from one folder and a new row in another,
  #   in whichever order the folders are synced. So nothing is decided before the
  #   end of the run: gone here and new there is one move. Gone and nowhere else
  #   is deleted, when the run got through every folder and read all that had
  #   come into each. A run reads so much of a folder and no more, and mail moved
  #   into the part it didn't read would look deleted: then nothing is said of
  #   mail that is gone, in this run or a later one (which finds old mail).
  # - A copy is nothing. Mail archived here keeps its row and gets a second one in
  #   the server's archive folder; some servers show one message in several folders.
  #
  # - Mail new in Sent was sent by another mail program (mail.sent). Mail sent from
  #   here is in Sent before the sync gets there, and said when it went out
  #   (SmtpSendService): the sync finds that row by its Message-ID. So is mail the
  #   account had before this run under that Message-ID: it isn't new.
  #
  # Mail is told apart by its Message-ID, and two mails that have the same one by
  # their sender, subject and date (Message#same_mail?).
  class SyncEvents
    # The servers' clocks and this one's needn't agree
    CLOCK_SLACK = 1.hour
    # Mail that turns up in these has not come in: it was sent, written or thrown away, or
    # the server took it for junk (nobody is woken for spam; moved to the inbox it is a move)
    NO_INBOX = [ "Sent", "Drafts", Account::TRASH, Account::JUNK ].freeze

    # What is kept of a message until the run is over: enough to tell it apart and to
    # say what it was, without what it says. A run can see thousands.
    KEPT = %w[id mail_account_id message_id folder uid draft from_address from_name subject sent_at to_addresses in_reply_to].freeze

    Arrival = Struct.new(:message, :received_at, :new_number)

    def initialize(account)
      @account = account
      @synced_before = account.last_synced_at
      @highest = {}
      @arrived = []
      @left = []
    end

    # Before a folder is synced: the highest number it has given so far
    def syncing(folder)
      @highest[folder] = @account.messages.where(folder: folder).maximum(:uid) unless @highest.key?(folder)
    end

    # A row the sync made: `received_at` is when the server took the mail in (INTERNALDATE)
    def arrived(message, received_at)
      highest = @highest[message.folder]
      @arrived << Arrival.new(kept(message), time_of(received_at), highest.nil? || message.uid.to_i > highest)
    end

    # A row the sync removed, because its folder no longer has the mail
    def left(message)
      @left << kept(message)
    end

    # Mail a folder has that this run didn't fetch (ImapSyncService reads so much per
    # run, and of a very big folder only the last months). Under the numbers the folder
    # had, it is old mail still to come into view. Above them it came into the folder
    # since, from somewhere: mail that left another folder may be among it.
    def unread(folder, uids)
      highest = @highest[folder]
      @unread ||= uids.any? { |uid| highest.nil? || uid > highest }
    end

    # `complete`: the run got through every folder, so mail that is gone is gone
    def record(complete:)
      Event.signal_once { record_all(complete: complete) }
    end

    private
      def record_all(complete:)
        departures = @left.reject(&:draft?).group_by(&:id_on_server)

        @arrived.sort_by { |arrival| arrival.received_at || Time.current }.each do |arrival|
          message = arrival.message
          departed = departures.fetch(message.id_on_server, []).select { |gone| gone.same_mail?(message) }
          if departed.any?
            departures[message.id_on_server] -= departed
            record_move(message, departed.first.folder)
          elsif new_mail?(arrival) && !copy?(message)
            message.record_event(:received)
          elsif sent_elsewhere?(arrival)
            message.record_sent
          end
        end

        return unless complete && !@unread

        departures.values.flatten.uniq(&:id_of_its_own).each do |message|
          # Out of the trash and nowhere else: the server emptied it, which was said when it went in
          next if message.folder == Account::TRASH || copy?(message)

          message.record_event(:deleted)
        end
      end

      def record_move(message, was_in)
        kind = if message.folder == Account::TRASH then :deleted
        elsif message.folder == @account.archive_folder.presence then :archived
        elsif was_in == @account.archive_folder.presence then :unarchived
        else :moved
        end
        message.record_event(kind, moved_from: was_in)
      end

      def new_mail?(arrival)
        return false if arrival.message.folder.in?(NO_INBOX) || arrival.message.folder == @account.archive_folder.presence

        new_on_server?(arrival)
      end

      def sent_elsewhere?(arrival)
        message = arrival.message
        message.folder == "Sent" && new_on_server?(arrival) &&
          !@account.messages.where(message_id: message.message_id).where.not(id: arrived_ids).exists?
      end

      # Given a higher number than its folder had, and taken in since the last sync
      def new_on_server?(arrival)
        return false if @synced_before.nil? || !arrival.new_number

        arrival.received_at.nil? || arrival.received_at >= @synced_before - CLOCK_SLACK
      end

      def arrived_ids
        @arrived_ids ||= @arrived.map { |arrival| arrival.message.id }
      end

      # The same mail in another folder too. Mail to yourself is in Sent and comes in as well.
      def copy?(message)
        @account.messages.where(message_id: [ message.id_on_server, message.id_of_its_own ]).where.not(id: message.id)
          .where.not(folder: %w[Sent Drafts]).any? { |other| other.same_mail?(message) }
      end

      def kept(message)
        Message.instantiate(message.attributes.slice(*KEPT)).tap { |light| light.account = @account }
      end

      def time_of(value)
        value.is_a?(Time) ? value : Time.zone.parse(value.to_s)
      rescue ArgumentError
        nil
      end
  end
end
