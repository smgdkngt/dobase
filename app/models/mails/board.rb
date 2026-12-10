# frozen_string_literal: true

module Mails
  # Builds the five status columns for a mail tool's board view:
  # - new: inbox (not archived) conversations with no active status
  # - picked_up, waiting_on_us, waiting_on_other: conversations with that status
  #   from any folder except Trash and Junk
  # - done: conversations whose status became done today (in Time.zone), from any
  #   folder except Trash and Junk
  #
  # Runs a constant number of indexed queries with no N+1.
  class Board
    COLUMNS = %w[new picked_up waiting_on_us waiting_on_other done].freeze
    PER_COLUMN = 50
    MAX_COLUMN_LIMIT = 500
    EXCLUDED_FOLDERS = [ Account::TRASH, Account::JUNK ].freeze

    # A message by its Message-ID so server copies (e.g. Archive) count once
    MESSAGE = "COALESCE(mail_messages.message_id, 'row-' || mail_messages.id)"

    Column = Data.define(:key, :conversations, :total_count, :limit, :has_more)
    ThreadSummary = Data.define(:thread_id, :latest_at, :latest_created_at, :count, :unread_count, :starred, :has_attachments)

    def self.valid_column?(column)
      COLUMNS.include?(column.to_s)
    end

    def self.status_for_column(column)
      column.to_s == "new" ? Note::CLEAR_STATUS : column.to_s
    end

    def self.in_inbox?(thread_messages)
      thread_messages.any? { |m| !m.trashed? && !m.draft? && !m.archived? && (m.folder.blank? || m.folder == "INBOX") }
    end

    def self.unarchivable_for_new(account, thread_messages)
      eligible = thread_messages.reject { |m| m.trashed? || m.draft? }
      archived_other_ids = eligible
        .select { |m| m.archived? && m.folder.present? && m.folder != "INBOX" && !account.in_archive_folder?(m) }
        .filter_map(&:message_id)
        .to_set

      eligible.select do |m|
        if account.in_archive_folder?(m)
          m.message_id.blank? || !archived_other_ids.include?(m.message_id)
        else
          m.archived? && (m.folder.blank? || m.folder == "INBOX")
        end
      end
    end

    def self.can_move_to_new?(account, thread_messages)
      in_inbox?(thread_messages) || unarchivable_for_new(account, thread_messages).any?
    end

    def self.column_label(column)
      case column.to_s
      when "new"              then Translation.translate("New")
      when "picked_up"        then Translation.translate("Picked up")
      when "waiting_on_us"    then Translation.translate("Waiting on us")
      when "waiting_on_other" then Translation.translate("Waiting on other")
      when "done"             then Translation.translate("Done")
      end
    end

    def initialize(account, more: nil, limit: nil, per_column: PER_COLUMN, now: Time.zone.now)
      @account = account
      @more = more.to_s.presence_in(COLUMNS)
      @per_column = [ per_column.to_i, 1 ].max
      @requested_limit = limit.present? ? limit.to_i : nil
      @now = now
    end

    def columns
      @columns ||= load_columns
    end

    def limit_for(column_key)
      return @per_column unless @more == column_key

      if @requested_limit && @requested_limit > @per_column
        @requested_limit.clamp(@per_column, MAX_COLUMN_LIMIT)
      else
        [ @per_column * 2, MAX_COLUMN_LIMIT ].min
      end
    end

    def next_limit_for(column_key)
      [ limit_for(column_key) + @per_column, MAX_COLUMN_LIMIT ].min
    end

    private

    attr_reader :account

    def load_columns
      day_start = @now.in_time_zone.beginning_of_day
      status_by_thread, active_status_keys, done_at_by_thread, synced_done_keys = resolve_thread_statuses(day_start)

      summaries_by_column = COLUMNS.index_with { [] }

      # Column "new": unarchived inbox threads without any active status, plus Done
      # threads that received a newer unarchived message in the inbox (by arrival time)
      inbox_summaries = summarize_threads(account.messages.inbox.not_archived)
      inbox_summaries.each do |summary|
        if !active_status_keys.include?(summary.thread_id)
          summaries_by_column["new"] << summary
        elsif (done_at = done_at_by_thread[summary.thread_id]) && summary.latest_created_at.present? && summary.latest_created_at > done_at
          summaries_by_column["new"] << summary
          status_by_thread.delete(summary.thread_id)
        end
      end

      # Status columns: eligible messages across every folder except Trash and Junk
      wanted_keys = status_by_thread.keys
      if wanted_keys.any?
        status_summaries = wanted_keys.each_slice(Account::THREAD_SLICE).flat_map do |slice|
          summarize_threads(eligible_messages_scope.where(thread_id: slice))
        end
        status_summaries.each do |summary|
          col = status_by_thread[summary.thread_id]
          next unless col
          if col == "done" && synced_done_keys.include?(summary.thread_id)
            next unless summary.latest_at.present? && summary.latest_at >= day_start
          end

          summaries_by_column[col] << summary
        end
      end

      sliced_by_column = {}
      totals_by_column = {}
      COLUMNS.each do |col_key|
        sorted = summaries_by_column[col_key].sort_by { |summary| summary.latest_at || Time.at(0) }.reverse
        totals_by_column[col_key] = sorted.size
        sliced_by_column[col_key] = sorted.first(limit_for(col_key))
      end

      displayed_thread_ids = sliced_by_column.values.flatten.map(&:thread_id).uniq
      hydrated = hydrate_threads(displayed_thread_ids)

      COLUMNS.map do |col_key|
        limit = limit_for(col_key)
        total = totals_by_column[col_key]
        cards = sliced_by_column[col_key].filter_map { |summary| build_card(col_key, summary, hydrated) }
        Column.new(
          key: col_key,
          conversations: cards,
          total_count: total,
          limit: limit,
          has_more: total > cards.size && limit < MAX_COLUMN_LIMIT
        )
      end
    end

    # Resolves effective statuses across the whole account in two indexed queries:
    # 1. Latest status-bearing note per thread_key (including "none" which clears status)
    # 2. Active IMAP-synced statuses from mail_thread_statuses for threads without a status note
    def resolve_thread_statuses(day_start)
      latest_status_notes = Note.find_by_sql([ <<~SQL.squish, account.id ])
        SELECT id, thread_key, status, created_at
        FROM (
          SELECT id, thread_key, status, created_at,
            ROW_NUMBER() OVER (PARTITION BY thread_key ORDER BY created_at DESC, id DESC) AS rn
          FROM mail_notes
          WHERE mail_account_id = ? AND status IS NOT NULL
        ) ranked
        WHERE rn = 1
      SQL

      synced_rows = account.thread_statuses.active.pluck(:thread_key, :status, :updated_at)

      note_status_keys = Set.new
      active_status_keys = Set.new
      status_by_thread = {}
      done_at_by_thread = {}
      synced_done_keys = Set.new

      latest_status_notes.each do |note|
        note_status_keys.add(note.thread_key)
        next if note.clears_status?

        active_status_keys.add(note.thread_key)
        if note.status == "done"
          done_at_by_thread[note.thread_key] = note.created_at
          next if note.created_at.nil? || note.created_at < day_start
        end

        status_by_thread[note.thread_key] = note.status
      end

      synced_rows.each do |thread_key, status, updated_at|
        next if note_status_keys.include?(thread_key)

        active_status_keys.add(thread_key)
        if status == "done"
          done_at_by_thread[thread_key] = updated_at
          next if updated_at.nil? || updated_at < day_start
          synced_done_keys.add(thread_key)
        end

        status_by_thread[thread_key] = status
      end

      [ status_by_thread, active_status_keys, done_at_by_thread, synced_done_keys ]
    end

    def eligible_messages_scope
      account.messages.not_trashed.not_draft
        .where("mail_messages.folder IS NULL OR mail_messages.folder NOT IN (?)", EXCLUDED_FOLDERS)
    end

    def summarize_threads(scope)
      time_type = Message.type_for_attribute(:sent_at)
      scope.group(:thread_id).pluck(
        :thread_id,
        Arel.sql("MAX(COALESCE(mail_messages.sent_at, mail_messages.created_at))"),
        Arel.sql("MAX(mail_messages.created_at)"),
        Arel.sql("COUNT(DISTINCT mail_messages.message_id)"),
        Arel.sql("COUNT(DISTINCT #{MESSAGE}) - COUNT(DISTINCT CASE WHEN mail_messages.read = 1 THEN #{MESSAGE} END)"),
        Arel.sql("MAX(CASE WHEN mail_messages.starred = 1 AND mail_messages.trashed = 0 AND mail_messages.draft = 0 THEN 1 ELSE 0 END)"),
        Arel.sql("MAX(CASE WHEN mail_messages.has_attachments = 1 THEN 1 ELSE 0 END)")
      ).map do |thread_id, latest_at, latest_created_at, count, unread, starred, attachments|
        ThreadSummary.new(thread_id, time_type.cast(latest_at), time_type.cast(latest_created_at), count, unread.to_i, starred == 1, attachments == 1)
      end
    end

    def hydrate_threads(thread_ids)
      return { messages: {}, notes: {}, labels: {} } if thread_ids.empty?

      messages = thread_ids.each_slice(Account::THREAD_SLICE).flat_map do |slice|
        eligible_messages_scope.where(thread_id: slice).select(*board_columns).to_a
      end
      messages_by_thread = messages
        .sort_by { |message| [ message.sent_at || message.created_at || Time.at(0), message.id ] }
        .reverse
        .group_by(&:thread_id)

      thread_keys = messages_by_thread.values.filter_map { |list| list.first&.thread_key }.uniq
      {
        messages: messages_by_thread,
        notes: Note.summaries_for(account, thread_keys),
        labels: Label.names_by_thread(account, thread_keys)
      }
    end

    def build_card(col_key, summary, hydrated)
      thread_messages = hydrated[:messages][summary.thread_id]
      return if thread_messages.blank?

      latest_overall = thread_messages.first
      primary = if col_key == "new"
        thread_messages.find { |message| message.folder == "INBOX" && !message.archived? } || latest_overall
      else
        thread_messages.find { |message| message.folder != "Sent" } || latest_overall
      end

      thread_key = primary.thread_key
      note_summary = hydrated[:notes][thread_key]
      status_note = note_summary&.dig(:status_note)
      resolved_status = col_key == "new" ? nil : col_key
      status_stale = resolved_status.present? && Note.status_stale?(status_note, thread_messages, account: account)
      displayed_date = (col_key == "new" ? primary : latest_overall)

      {
        id: primary.id,
        thread_id: summary.thread_id,
        subject: latest_overall.normalized_subject.presence || "(No subject)",
        from: primary.display_from,
        from_address: primary.from_address,
        preview: latest_overall.read_attribute(:board_preview_text).to_s.gsub(/\s+/, " ").strip.truncate(120),
        sent_at: displayed_date.sent_at || displayed_date.created_at,
        read: summary.unread_count.zero?,
        starred: summary.starred,
        has_attachments: summary.has_attachments,
        count: summary.count,
        unread_count: summary.unread_count,
        folder: account.view_of(primary),
        can_move_to_new: self.class.can_move_to_new?(account, thread_messages),
        status: resolved_status,
        status_stale: status_stale,
        latest_note: note_summary&.dig(:latest_note),
        labels: hydrated[:labels].fetch(thread_key, [])
      }
    end

    def board_columns
      [
        *(Message.column_names - %w[body_html body_plain quote_html list_unsubscribe]).map { |column| "mail_messages.#{column}" },
        Arel.sql("substr(mail_messages.body_plain, 1, 1000) AS board_preview_text")
      ]
    end
  end
end
