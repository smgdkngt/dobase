# frozen_string_literal: true

module Calendars
  class Event < ApplicationRecord
    include Trackable
    self.table_name = "calendar_events"

    # The title of synced events and invitations that come without one (SUMMARY is optional in iCalendar)
    UNTITLED = "(No title)"

    belongs_to :calendar, class_name: "Calendars::Calendar"
    has_one :account, through: :calendar

    # Aliases for cleaner view access
    alias_attribute :start_time, :starts_at
    alias_attribute :end_time, :ends_at

    # Virtual attributes for recurrence form
    attr_accessor :recurrence_frequency,    # "none", "daily", "weekly", "monthly", "yearly"
                  :recurrence_interval,     # integer >= 1
                  :recurrence_days_of_week, # array of day abbreviations: ["MO", "WE", "FR"]
                  :recurrence_monthly_by,   # "day_of_month" or "day_of_week"
                  :recurrence_end_type,     # "never", "count", "until"
                  :recurrence_count,        # integer
                  :recurrence_until,        # date string
                  :syncing                  # true during CalDAV sync saves

    # What a listener outside the browser hears changed (Event), by the name it hears it under:
    # when, what and where. The rest (attendees, what the server keeps) changes too often to say.
    TOLD_CHANGES = { "summary" => "title", "starts_at" => "starts_at", "ends_at" => "ends_at", "all_day" => "all_day",
                     "location" => "location", "calendar_id" => "calendar", "recurrence_overrides_json" => "occurrences" }.freeze

    ISO_DATE = /\A\d{4}-\d{2}-\d{2}\z/

    # Alerts, as minutes before the start (Calendars::Reminder): written to the calendar's server
    # as VALARMs, given by the calendar app on someone's phone or computer
    serialize :reminders, coder: JSON

    before_validation :pin_all_day_to_dates, if: :all_day_times_to_pin?
    before_validation :resolve_reminders
    before_validation :build_recurrence_from_form, if: :recurrence_frequency_provided?
    before_validation :clear_stale_recurrence_overrides, unless: :syncing

    # Made, changed or removed here, through the API or by a sync: each is an event, unless
    # nothing that is told changed. A calendar's first sync is quiet (CaldavSyncService).
    after_create { record_event(:created) }
    after_update do
      changed = TOLD_CHANGES.filter_map do |attribute, told|
        next unless saved_change_to_attribute?(attribute)
        next if attribute == "recurrence_overrides_json" && !recurrence_overrides_meaningfully_changed?

        told
      end
      record_event(:updated, changed: changed) if changed.any?
    end
    after_destroy { record_event(:deleted) }

    validates :uid, presence: true
    validates :summary, presence: true
    validates :starts_at, presence: true
    validates :ends_at, presence: true
    validate :ends_at_after_starts_at
    validate :reminders_readable

    scope :in_range, ->(start_date, end_date) {
      where("starts_at < ? AND ends_at > ?", end_date, start_date)
    }
    # Timed events on these days in the current time zone, and all-day events on these dates
    scope :during, ->(first_day, last_day) {
      where(all_day: [ false, nil ]).in_range(first_day.beginning_of_day, last_day.end_of_day)
        .or(where(all_day: true).in_range(first_day.to_time(:utc), (last_day + 1).to_time(:utc)))
    }
    # Changed here, and not at the server yet
    scope :unsent, -> { where.not(unsent_since: nil) }
    scope :recurring, -> { where(is_recurring: true) }
    scope :non_recurring, -> { where(is_recurring: false) }
    scope :by_start, -> { order(starts_at: :asc) }

    STATUSES = %w[tentative confirmed cancelled].freeze

    validates :status, inclusion: { in: STATUSES }, allow_nil: true

    def unsent? = unsent_since.present?

    # Whether what someone did here is still the newest there is, for an event that turns out to be changed
    # on the server too. After waiting for the server for a while it isn't.
    def newest_here? = unsent_since.nil? || unsent_since > 30.minutes.ago

    # The calendar the server still has it in, while a move to this one hasn't got there. Nil otherwise
    def calendar_left
      return if remote_href.blank?

      path = ->(address) { CGI.unescape(URI(address.to_s).path.to_s) }
      calendar.account.calendars.where.not(id: calendar_id).with_address.find { |other| path[remote_href].start_with?("#{path[other.remote_url].chomp("/")}/") }
    rescue URI::InvalidURIError
      nil
    end

    # A change the server turned down, or that waited for a day, doesn't stay here as if the server had it: the
    # next sync reads the calendar whole and puts back what is there. After a move that is the calendar it came from.
    # Changed again meanwhile, it is on its way anew, and stays.
    def take_back!
      turned_down = unsent_since
      with_lock do
        next if unsent_since != turned_down

        calendars = [ calendar, calendar_left ].compact
        update!(calendar: calendars.last) if calendars.many?
        no_longer_unsent!
        calendars.each { |each| each.update_columns(ctag: nil) }
      end
    end

    # The server has this change, or won't have it. One made since is still on its way
    def no_longer_unsent!
      self.class.where(id: id, unsent_since: unsent_since).update_all(unsent_since: nil, updated_at: Time.current) if unsent_since
    end

    # Nil until they were read or set: an event synced before Dobase kept alerts has them only in
    # what the server sent, and is changed here with those, not without them.
    def reminders
      stored = super
      return stored if stored
      return [] unless raw_icalendar.to_s.include?("BEGIN:VALARM")

      @reminders_from_server ||= IcsParserService.new(raw_icalendar).parse[:reminders]
    end

    # What someone wrote (75, "45m", "1d@17:00", blanks for none) is read when the event is
    # validated, once its start is known: a time on a day before counts from that start.
    def reminders=(values)
      @reminders_written = values.nil? ? [] : Array(values)
      super(@reminders_written)
    end

    def reminder_list
      reminders.map { |minutes| { minutes: minutes, label: Calendars::Reminder.label(minutes, starts_at: starts_at, all_day: all_day?) } }
    end

    # Populate virtual attributes from existing RRULE for editing
    def load_recurrence_for_form
      self.recurrence_interval ||= 1
      self.recurrence_days_of_week ||= []
      self.recurrence_monthly_by ||= "day_of_month"
      self.recurrence_end_type ||= "never"

      if rrule.blank?
        self.recurrence_frequency = "none"
        return
      end

      parts = parse_rrule_parts
      self.recurrence_frequency = parts[:freq]&.downcase || "none"
      self.recurrence_interval = parts[:interval] || 1
      self.recurrence_days_of_week = extract_days_from_rrule(parts)
      self.recurrence_monthly_by = parts[:byday].present? ? "day_of_week" : "day_of_month"
      self.recurrence_end_type = if parts[:count]
        "count"
      elsif parts[:until]
        "until"
      else
        "never"
      end
      self.recurrence_count = parts[:count]
      self.recurrence_until = parse_until_date(parts[:until])
    end

    # Whether this RRULE can be edited in the form (no exotic features)
    def recurrence_editable?
      return true if rrule.blank?
      parts = parse_rrule_parts
      unsupported = parts.keys - %i[freq interval byday bymonthday count until]
      unsupported.empty?
    end

    # Human-readable recurrence description
    def recurrence_description
      return nil unless is_recurring? && rrule.present?
      parts = parse_rrule_parts
      freq = parts[:freq]&.downcase
      interval = (parts[:interval] || 1).to_i

      desc = case freq
      when "daily"
        interval == 1 ? _("Daily") : _("Every %{count} days", count: interval)
      when "weekly"
        base = interval == 1 ? _("Weekly") : _("Every %{count} weeks", count: interval)
        if parts[:byday].present?
          day_names = parts[:byday].split(",").filter_map { |d| day_full_name(d) }
          day_names.any? ? _("%{base} on %{days}", base: base, days: day_names.map { |name| _(name) }.join(I18n.t("support.array.words_connector"))) : base
        else
          base
        end
      when "monthly"
        base = interval == 1 ? _("Monthly") : _("Every %{count} months", count: interval)
        if parts[:bymonthday].present?
          _("%{base} on day %{day}", base: base, day: Translation.digits(parts[:bymonthday]))
        elsif parts[:byday].present?
          _("%{base} on %{days}", base: base, days: ordinal_day_description(parts[:byday]))
        else
          base
        end
      when "yearly"
        interval == 1 ? _("Yearly") : _("Every %{count} years", count: interval)
      else
        rrule
      end

      if parts[:count].present?
        desc = _("%{description}, %{count} times", description: desc, count: parts[:count].to_i)
      elsif parts[:until].present?
        if (until_date = parse_until_date(parts[:until]))
          desc = _("%{description}, until %{date}", description: desc, date: ApplicationController.helpers.format_date(Date.parse(until_date), year: true))
        end
      end

      desc
    end

    def attendees
      return [] if attendees_json.blank?
      JSON.parse(attendees_json)
    rescue JSON::ParserError
      []
    end

    def attendees=(list)
      self.attendees_json = list.to_json
    end

    # The moved occurrences of a synced series, as the server has them
    def recurrence_overrides
      return [] if recurrence_overrides_json.blank?
      JSON.parse(recurrence_overrides_json)
    rescue JSON::ParserError
      []
    end

    def recurrence_overrides=(list)
      self.recurrence_overrides_json = list.presence&.to_json
    end

    def active_recurrence_overrides
      recurrence_overrides.reject { |override| override["excluded"] }
    end

    def excluded_recurrence_ids
      recurrence_overrides.select { |override| override["excluded"] }.filter_map { |override| override["recurrence_id"] }
    end

    def schedule_time_zone
      return nil if recurrence_schedule.blank?

      start = IceCube::Schedule.from_yaml(recurrence_schedule).start_time
      start.time_zone if start.respond_to?(:time_zone)
    rescue StandardError
      nil
    end

    def parse_occurrence_time(value)
      return nil if value.blank?

      if all_day?
        date = bare_date(value)
        return date.to_time(:utc) if date

        time = value.is_a?(Time) ? value : Time.zone.parse(value.to_s)
        return nil unless time

        (time.utc == time.utc.midnight ? time.utc.to_date : time.to_date).to_time(:utc)
      else
        time = value.is_a?(Time) ? value : Time.zone.parse(value.to_s)
        return nil unless time

        zone = schedule_time_zone
        zone ? time.in_time_zone(zone) : time
      end
    rescue ArgumentError, TypeError
      nil
    end

    def occurrence_key(time)
      all_day? ? time.utc.to_date.iso8601 : time.to_i
    end

    def canonical_recurrence_id(time)
      all_day? ? time.utc.to_date.to_time(:utc).iso8601 : time.iso8601
    end

    def build_occurrence(starts_at:, ends_at:, recurrence_id:, **changes)
      event_id = id
      occurrence = self.class.instantiate(attributes)
      occurrence.association(:calendar).target = calendar if association(:calendar).loaded?
      occurrence.assign_attributes(starts_at: starts_at, ends_at: ends_at, recurrence_id: canonical_recurrence_id(recurrence_id), **changes)
      occurrence.readonly!
      occurrence.define_singleton_method(:occurrence?) { true }
      occurrence.define_singleton_method(:master_event_id) { event_id }
      occurrence
    end

    def occurrence_at(occurrence_time)
      return nil unless is_recurring? && occurrence_time

      key = occurrence_key(occurrence_time)
      override = recurrence_overrides.find do |entry|
        parsed = parse_occurrence_time(entry["recurrence_id"])
        parsed && occurrence_key(parsed) == key
      end

      return nil if override&.dig("excluded")

      if override
        override_all_day = override.fetch("all_day", all_day?)
        starts = override_all_day ? Time.iso8601(override["starts_at"]).utc : Time.zone.parse(override["starts_at"])
        ends = override_all_day ? Time.iso8601(override["ends_at"]).utc : Time.zone.parse(override["ends_at"])
        build_occurrence(
          starts_at: starts,
          ends_at: ends,
          recurrence_id: occurrence_time,
          all_day: override_all_day,
          summary: override["summary"].presence || summary,
          description: override.key?("description") ? override["description"] : description,
          location: override.key?("location") ? override["location"] : location
        )
      elsif schedule_occurs_at?(occurrence_time)
        duration = ends_at - starts_at
        build_occurrence(starts_at: occurrence_time, ends_at: occurrence_time + duration, recurrence_id: occurrence_time)
      end
    end

    def update_occurrence(occurrence_time, attributes, updated_by: nil)
      unless is_recurring? && occurrence_time
        errors.add(:base, _("Invalid occurrence"))
        return false
      end

      current = occurrence_at(occurrence_time)
      unless current
        errors.add(:base, _("Occurrence not found"))
        return false
      end

      attrs = attributes.to_h.with_indifferent_access
      candidate = self.class.new(
        calendar: calendar,
        uid: uid,
        summary: attrs.key?(:summary) ? attrs[:summary] : current.summary,
        description: attrs.key?(:description) ? attrs[:description] : current.description,
        location: attrs.key?(:location) ? attrs[:location] : current.location,
        all_day: attrs.key?(:all_day) ? attrs[:all_day] : current.all_day?,
        start_time: attrs.key?(:start_time) ? attrs[:start_time] : (attrs.key?(:starts_at) ? attrs[:starts_at] : current.starts_at),
        end_time: attrs.key?(:end_time) ? attrs[:end_time] : (attrs.key?(:ends_at) ? attrs[:ends_at] : current.ends_at)
      )

      unless candidate.valid?
        candidate.errors.each { |error| errors.add(error.attribute, error.message) }
        return false
      end

      add_exception_to_schedule(occurrence_time)
      key = occurrence_key(occurrence_time)
      updated = recurrence_overrides.reject do |entry|
        parsed = parse_occurrence_time(entry["recurrence_id"])
        parsed && occurrence_key(parsed) == key
      end
      updated << {
        "recurrence_id" => canonical_recurrence_id(occurrence_time),
        "starts_at" => candidate.starts_at.iso8601,
        "ends_at" => candidate.ends_at.iso8601,
        "all_day" => candidate.all_day?,
        "summary" => candidate.summary,
        "description" => candidate.description.presence,
        "location" => candidate.location.presence
      }
      self.recurrence_overrides = updated
      self.updated_by = updated_by if updated_by
      save
    end

    def exclude_occurrence(occurrence_time, updated_by: nil)
      unless is_recurring? && occurrence_time
        errors.add(:base, _("Invalid occurrence"))
        return false
      end

      unless occurrence_at(occurrence_time)
        errors.add(:base, _("Occurrence not found"))
        return false
      end

      add_exception_to_schedule(occurrence_time)
      key = occurrence_key(occurrence_time)
      updated = recurrence_overrides.reject do |entry|
        parsed = parse_occurrence_time(entry["recurrence_id"])
        parsed && occurrence_key(parsed) == key
      end
      updated << { "recurrence_id" => canonical_recurrence_id(occurrence_time), "excluded" => true }
      self.recurrence_overrides = updated
      self.updated_by = updated_by if updated_by
      save
    end

    def duration_minutes
      ((ends_at - starts_at) / 60).to_i
    end

    def duration_hours
      duration_minutes / 60.0
    end

    def multi_day?
      starts_at.to_date != ends_at.to_date
    end

    # All-day events are about dates, not times. They run from midnight UTC on their first day
    # to midnight UTC after their last, like dates in iCalendar, so they fall on the same days
    # in every time zone.
    def first_day
      all_day? ? starts_at.utc.to_date : starts_at.to_date
    end

    # An event that ends at midnight ends on the day before
    def last_day
      return ends_at.utc.to_date - 1 if all_day?

      ends_at == ends_at.beginning_of_day && ends_at > starts_at ? ends_at.to_date - 1 : ends_at.to_date
    end

    # The copies Tools::CalendarsController makes for each occurrence of a
    # recurring event answer true.
    def occurrence?
      false
    end

    def record_event(kind, **data)
      ::Event.record("calendar.event_#{kind}", tool: calendar.account.tool, record: self, title: summary,
        starts_at: starts_at&.utc&.iso8601, ends_at: ends_at&.utc&.iso8601, all_day: all_day?,
        location: location.presence, calendar: calendar.name, **data)
    end

    private

    DAY_SYMBOLS = { "SU" => :sunday, "MO" => :monday, "TU" => :tuesday,
                    "WE" => :wednesday, "TH" => :thursday, "FR" => :friday, "SA" => :saturday }.freeze
    DAY_FULL_NAMES = { "MO" => "Monday", "TU" => "Tuesday", "WE" => "Wednesday",
                       "TH" => "Thursday", "FR" => "Friday", "SA" => "Saturday", "SU" => "Sunday" }.freeze
    WDAY_TO_ABBR = %w[SU MO TU WE TH FR SA].freeze

    def all_day_times_to_pin?
      all_day? && starts_at.present? && ends_at.present? &&
        (will_save_change_to_all_day? || will_save_change_to_starts_at? || will_save_change_to_ends_at?)
    end

    # Takes the dates of the given times in the user's time zone. Times at midnight UTC stand for
    # their UTC date already: that's how synced events and invitations arrive. An end at midnight
    # is the start of the day after the event, like DTEND.
    def pin_all_day_to_dates
      starts, ends = [ starts_at, ends_at ].map { |time| time.utc == time.utc.midnight ? time.utc : time }
      ends -= 1.day if ends == ends.midnight && ends > starts

      self.starts_at = starts.to_date.to_time(:utc)
      self.ends_at = (ends.to_date + 1).to_time(:utc)
    end

    def bare_date(value)
      Date.iso8601(value) if value.is_a?(String) && value.match?(ISO_DATE)
    rescue Date::Error
      nil
    end

    def recurrence_frequency_provided?
      recurrence_frequency.present?
    end

    # All-day events repeat on dates, so their schedule runs in UTC like their times
    def recurrence_start
      all_day? ? starts_at.utc : starts_at
    end

    def build_recurrence_from_form
      return clear_recurrence if recurrence_frequency == "none"

      new_rrule = build_rrule_string
      keep_exceptions = persisted? && !will_save_change_to_starts_at? && !will_save_change_to_all_day? && same_rrule?(new_rrule, rrule_in_database)
      if keep_exceptions && recurrence_schedule.present?
        self.is_recurring = true
        self.rrule = rrule_in_database
        return
      end

      previous_exceptions = keep_exceptions ? existing_exception_times : []

      schedule = IceCube::Schedule.new(recurrence_start)

      rule = case recurrence_frequency
      when "daily"  then IceCube::Rule.daily(interval_value)
      when "weekly"  then build_weekly_rule
      when "monthly" then build_monthly_rule
      when "yearly"  then IceCube::Rule.yearly(interval_value)
      else return clear_recurrence
      end

      rule = apply_end_condition(rule)
      schedule.add_recurrence_rule(rule)
      previous_exceptions.each { |time| schedule.add_exception_time(time) }

      self.is_recurring = true
      self.rrule = keep_exceptions ? rrule_in_database : new_rrule
      self.recurrence_schedule = schedule.to_yaml
      self.recurrence_overrides_json = nil unless keep_exceptions || will_save_change_to_recurrence_overrides_json?
    end

    def clear_recurrence
      self.is_recurring = false
      self.rrule = nil
      self.recurrence_schedule = nil
      self.recurrence_overrides_json = nil
    end

    def clear_stale_recurrence_overrides
      return unless persisted? && is_recurring? && !will_save_change_to_recurrence_overrides_json?
      return unless will_save_change_to_starts_at? || will_save_change_to_all_day? ||
        (will_save_change_to_rrule? && !same_rrule?(rrule, rrule_in_database))

      self.recurrence_overrides_json = nil
    end

    def schedule_occurs_at?(time)
      return false if recurrence_schedule.blank?

      IceCube::Schedule.from_yaml(recurrence_schedule).occurs_at?(time)
    rescue StandardError
      false
    end

    def existing_exception_times
      exception_times_from_yaml(recurrence_schedule)
    end

    def exception_times_from_yaml(schedule_yaml)
      return [] if schedule_yaml.blank?

      IceCube::Schedule.from_yaml(schedule_yaml).exception_times
    rescue StandardError
      []
    end

    def recurrence_overrides_meaningfully_changed?
      before_overrides, after_overrides = saved_change_to_recurrence_overrides_json
      before_schedule, after_schedule = saved_change_to_recurrence_schedule || [ recurrence_schedule, recurrence_schedule ]
      before_all_day = saved_change_to_all_day? ? saved_change_to_all_day.first : all_day?

      normalized_occurrence_state(before_overrides, before_schedule, series_all_day: before_all_day) !=
        normalized_occurrence_state(after_overrides, after_schedule, series_all_day: all_day?)
    end

    def normalized_occurrence_state(overrides_json, schedule_yaml, series_all_day:)
      entries = parse_overrides_json(overrides_json)
      active = []
      excluded = Set.new

      entries.each do |entry|
        next unless entry.is_a?(Hash)

        rec_id = normalize_override_time(entry["recurrence_id"], as_date: series_all_day)
        if entry["excluded"]
          excluded.add(rec_id) if rec_id
        else
          entry_all_day = entry.key?("all_day") ? !!entry["all_day"] : series_all_day
          active << {
            "recurrence_id" => rec_id,
            "starts_at" => normalize_override_time(entry["starts_at"], as_date: entry_all_day),
            "ends_at" => normalize_override_time(entry["ends_at"], as_date: entry_all_day),
            "all_day" => entry_all_day,
            "summary" => entry["summary"].presence,
            "description" => entry["description"].presence,
            "location" => entry["location"].presence
          }
        end
      end

      active_ids = active.filter_map { |entry| entry["recurrence_id"] }.to_set
      exception_times_from_yaml(schedule_yaml).each do |time|
        rec_id = normalize_override_time(time, as_date: series_all_day)
        excluded.add(rec_id) if rec_id && !active_ids.include?(rec_id)
      end

      [
        active.sort_by { |entry| [ entry["recurrence_id"].to_s, entry["starts_at"].to_s, entry["summary"].to_s ] },
        excluded.to_a.sort
      ]
    end

    def parse_overrides_json(json)
      return [] if json.blank?

      parsed = JSON.parse(json)
      parsed.is_a?(Array) ? parsed : []
    rescue JSON::ParserError
      []
    end

    def normalize_override_time(value, as_date:)
      return nil if value.blank?

      time = if value.is_a?(Time)
        value
      elsif (date = bare_date(value))
        date.to_time(:utc)
      else
        Time.iso8601(value.to_s)
      end
      as_date ? time.utc.to_date.iso8601 : time.utc.iso8601
    rescue ArgumentError, TypeError
      time = Time.zone.parse(value.to_s)
      return value.to_s unless time

      as_date ? time.utc.to_date.iso8601 : time.utc.iso8601
    end

    def add_exception_to_schedule(occurrence_time)
      return if recurrence_schedule.blank?

      schedule = IceCube::Schedule.from_yaml(recurrence_schedule)
      key = occurrence_key(occurrence_time)
      unless schedule.exception_times.any? { |time| occurrence_key(time) == key }
        schedule.add_exception_time(occurrence_time)
      end
      self.recurrence_schedule = schedule.to_yaml
    end

    def interval_value
      (recurrence_interval.presence || 1).to_i.clamp(1, 99)
    end

    def build_weekly_rule
      rule = IceCube::Rule.weekly(interval_value)
      if recurrence_days_of_week.present?
        days = Array(recurrence_days_of_week).filter_map { |d| day_symbol(d) }
        rule = rule.day(*days) if days.any?
      end
      rule
    end

    def build_monthly_rule
      rule = IceCube::Rule.monthly(interval_value)
      if recurrence_monthly_by == "day_of_week"
        wday = recurrence_start.wday
        week_of_month = ((recurrence_start.day - 1) / 7) + 1
        day_sym = Date::DAYNAMES[wday].downcase.to_sym
        rule.day_of_week(day_sym => [ week_of_month ])
      else
        rule.day_of_month(recurrence_start.day)
      end
    end

    def apply_end_condition(rule)
      case recurrence_end_type
      when "count"
        rule.count(recurrence_count.to_i.clamp(1, 999))
      when "until"
        until_date = Date.parse(recurrence_until)
        rule.until(all_day? ? until_date.to_time(:utc).end_of_day : until_date.end_of_day)
      else
        rule
      end
    rescue ArgumentError, TypeError
      rule
    end

    def build_rrule_string
      parts = [ "FREQ=#{recurrence_frequency.upcase}" ]
      int = interval_value
      parts << "INTERVAL=#{int}" if int > 1

      if recurrence_frequency == "weekly"
        # What was sent, but only days: the rule goes to the calendar server as it is
        days = Array(recurrence_days_of_week).map { |day| day.to_s.strip.upcase }.uniq & WDAY_TO_ABBR
        parts << "BYDAY=#{days.join(',')}" if days.any?
      end

      if recurrence_frequency == "monthly"
        # Same default as build_monthly_rule: the day of the month.
        if recurrence_monthly_by == "day_of_week"
          week_num = ((recurrence_start.day - 1) / 7) + 1
          day_abbr = WDAY_TO_ABBR[recurrence_start.wday]
          parts << "BYDAY=#{week_num}#{day_abbr}"
        else
          parts << "BYMONTHDAY=#{recurrence_start.day}"
        end
      end

      case recurrence_end_type
      when "count"
        parts << "COUNT=#{recurrence_count.to_i.clamp(1, 999)}"
      when "until"
        parts << "UNTIL=#{Date.parse(recurrence_until).strftime('%Y%m%dT235959Z')}"
      end

      parts.join(";")
    rescue ArgumentError, TypeError
      parts.join(";")
    end

    def parse_rrule_parts(rule_string = rrule)
      return {} if rule_string.blank?
      rule_string.split(";").each_with_object({}) do |part, hash|
        key, value = part.split("=", 2)
        next if key.blank?

        hash[key.strip.downcase.to_sym] = value&.strip
      end
    end

    def rrule_meaning(rule_string)
      return nil if rule_string.blank?

      parts = parse_rrule_parts(rule_string)
      freq = parts[:freq]&.upcase
      return nil if freq.blank?

      byday = parts[:byday].to_s.split(",").filter_map { |d| d.strip.upcase.sub(/\A\+/, "").presence }.sort
      bymonthday = parts[:bymonthday].to_s.split(",").filter_map { |d| d.strip.presence&.to_i }.sort

      if freq == "WEEKLY" && byday.empty? && starts_at.present?
        byday = [ WDAY_TO_ABBR[recurrence_start.wday] ]
      elsif freq == "MONTHLY" && byday.empty? && bymonthday.empty? && starts_at.present?
        bymonthday = [ recurrence_start.day ]
      end

      extra = parts.except(:freq, :interval, :byday, :bymonthday, :count, :until, :wkst)
        .transform_values { |v| v.to_s.split(",").map { |item| item.strip.upcase }.sort }

      {
        freq: freq,
        interval: (parts[:interval].presence || 1).to_i,
        byday: byday,
        bymonthday: bymonthday,
        count: parts[:count]&.to_i,
        until: parse_until_date(parts[:until]),
        extra: extra
      }
    end

    def same_rrule?(first, second)
      first_meaning = rrule_meaning(first)
      second_meaning = rrule_meaning(second)
      first_meaning.present? && first_meaning == second_meaning
    end

    def extract_days_from_rrule(parts)
      return [] unless parts[:byday].present?
      # Strip ordinal prefixes for monthly (e.g., "2MO" -> "MO")
      parts[:byday].split(",").map { |d| d.gsub(/^\d+/, "") }
    end

    def parse_until_date(until_str)
      return nil if until_str.blank?
      # UNTIL format: 20260630T235959Z or 20260630
      until_str.gsub(/T.*/, "").then { |s| Date.strptime(s, "%Y%m%d").iso8601 }
    rescue ArgumentError, TypeError
      nil
    end

    def day_symbol(abbr)
      DAY_SYMBOLS[abbr.to_s.upcase.gsub(/[^A-Z]/, "")]
    end

    def day_full_name(abbr)
      code = abbr.to_s.upcase.gsub(/[^A-Z]/, "")
      DAY_FULL_NAMES[code]
    end

    def ordinal_day_description(byday)
      if byday =~ /^(\d+)([A-Z]{2})$/
        ordinals = { 1 => _("1st"), 2 => _("2nd"), 3 => _("3rd"), 4 => _("4th"), 5 => _("5th") }
        ordinal = ordinals[$1.to_i] || "#{$1.to_i}th"
        _("the %{ordinal} %{weekday}", ordinal: ordinal, weekday: _(day_full_name($2).to_s))
      else
        byday
      end
    end

    def resolve_reminders
      return unless @reminders_written

      written, @reminders_written = @reminders_written, nil
      @reminder_errors = []
      minutes = written.reject { |value| value.to_s.strip.in?([ "", "none" ]) }.filter_map do |value|
        Calendars::Reminder.parse(value, starts_at: starts_at, all_day: all_day?)
      rescue Calendars::Reminder::Invalid => e
        @reminder_errors << e.message
        nil
      end
      self.reminders = minutes.uniq.sort
      @reminders_written = nil
    end

    def reminders_readable
      Array(@reminder_errors).each { |message| errors.add(:reminders, message) }
      errors.add(:reminders, _("are more than %{limit}", limit: Calendars::Reminder::LIMIT)) if reminders.size > Calendars::Reminder::LIMIT
    end

    def ends_at_after_starts_at
      return unless starts_at && ends_at
      # An all-day event lasts a day at least
      errors.add(:ends_at, _("must be after the start")) if all_day? ? ends_at <= starts_at : ends_at < starts_at
    end
  end
end
