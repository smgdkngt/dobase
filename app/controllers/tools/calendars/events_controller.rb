# frozen_string_literal: true

module Tools
  module Calendars
    class EventsController < ApplicationController
      include ToolScoped

      # Recurrence fields besides recurrence_frequency.
      RECURRENCE_FIELDS = %w[
        recurrence_interval recurrence_days_of_week recurrence_monthly_by
        recurrence_end_type recurrence_count recurrence_until
      ].freeze

      DISALLOWED_OCCURRENCE_FIELDS = (%w[calendar_id reminders status recurrence_frequency] + RECURRENCE_FIELDS).freeze

      allow_access_tokens only: %i[show create update destroy]
      before_action :set_calendar_account
      before_action :set_event, only: %i[show edit update destroy]
      before_action :refuse_change_that_does_not_last, only: %i[edit update destroy]

      def show
        if params[:occurrence].present? && @event.is_recurring?
          occurrence_time = @event.parse_occurrence_time(params[:occurrence])
          resolved = occurrence_time && @event.occurrence_at(occurrence_time)
          if resolved
            @occurrence = resolved.recurrence_id
            @event = resolved
          elsif request.format.json?
            render json: { error: "Occurrence not found" }, status: :not_found
            return
          end
        end

        respond_to do |format|
          format.html do
            render layout: false if request.headers["X-Requested-With"] == "XMLHttpRequest"
          end
          format.turbo_stream
          format.json
        end
      end

      def new
        @calendars = writable_calendars
        @calendar = default_calendar
        @event = @calendar.events.build(
          starts_at: parse_start_time(params[:starts_at]),
          ends_at: parse_end_time(params[:starts_at], params[:ends_at])
        )
        @event.load_recurrence_for_form
      end

      def create
        @calendars = writable_calendars
        @calendar = find_calendar(event_params[:calendar_id].presence || default_calendar&.id)
        @event = @calendar.events.build(event_params.except(:calendar_id))
        @event.uid = generate_uid
        @event.created_by = current_user
        @event.unsent_since = Time.current
        @event.updated_by = current_user

        if calendar_accepts_event? && @event.save
          PushEventJob.perform_later(@event.id, :create)
          notify_event_created

          respond_to do |format|
            format.html { redirect_to calendar_path_after_change, notice: _("Event created successfully."), status: :see_other }
            format.json { render :show, status: :created }
          end
        else
          respond_to do |format|
            format.html { render :new, status: :unprocessable_entity }
            format.json { render json: { errors: @event.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def edit
        @calendars = writable_calendars
        if params[:occurrence].present? && @event.is_recurring?
          occurrence_time = @event.parse_occurrence_time(params[:occurrence])
          @occurrence_event = occurrence_time && @event.occurrence_at(occurrence_time)
          @occurrence = @occurrence_event&.recurrence_id
        end
        @event.load_recurrence_for_form unless @occurrence
        render layout: false if turbo_frame_request?
      end

      def update
        occurrence_param = params[:occurrence].presence || params.dig(:calendars_event, :occurrence).presence
        return update_single_occurrence(occurrence_param) if occurrence_param.present?

        @calendars = writable_calendars
        @event.load_recurrence_for_form if partial_recurrence_update?
        @event.assign_attributes(event_params.except(:calendar_id).merge(updated_by: current_user, unsent_since: Time.current))
        @event.calendar = find_calendar(event_params[:calendar_id]) if event_params[:calendar_id].present?

        if calendar_accepts_event? && @event.save
          PushEventJob.perform_later(@event.id, @event.saved_change_to_calendar_id? ? :move : :update)

          respond_to do |format|
            format.html { redirect_to calendar_path_after_change, notice: _("Event updated successfully."), status: :see_other }
            format.json { render :show }
          end
        else
          respond_to do |format|
            format.html { render :edit, status: :unprocessable_entity }
            format.json { render json: { errors: @event.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def destroy
        occurrence_param = params[:occurrence].presence
        return destroy_single_occurrence(occurrence_param) if occurrence_param.present?

        # Store data needed for CalDAV delete before destroying locally
        event_data = {
          remote_href: @event.remote_href,
          etag: @event.etag,
          calendar_id: @event.calendar_id,
          uid: @event.uid
        }

        @event.destroy

        # Push delete to CalDAV server
        DeleteCalendarEventJob.perform_later(event_data)

        respond_to do |format|
          format.html { redirect_to calendar_path_after_change, notice: _("Event deleted successfully."), status: :see_other }
          format.json { head :no_content }
        end
      end

      private

      def set_calendar_account
        @calendar_account = @tool.calendar_account
        return if @calendar_account

        if request.format.json?
          render json: { error: "Calendar account not configured" }, status: :not_found
        else
          redirect_to new_tool_calendar_account_path(@tool), alert: _("Please configure your calendar account first.")
        end
      end

      def set_event
        @event = @calendar_account.events.find(params[:id])
        @calendar = @event.calendar
      end

      def refuse_change_that_does_not_last
        return if @calendar.takes_change_of?(@event)

        @event.errors.add(:calendar, _("is read-only"))
        respond_to do |format|
          format.html { redirect_to tool_calendar_event_path(@tool, @event), alert: @event.errors.full_messages.to_sentence, status: :see_other }
          format.json { render json: { errors: @event.errors.full_messages }, status: :unprocessable_entity }
        end
      end

      # Back to the calendar on a week that shows the change: the week the request came
      # from when the event is in it (or is gone, or is a series, which runs through many
      # weeks), and otherwise the event's own week. It used to be the week on the page every
      # time, which hid an event made for next month behind its own success notice.
      #
      # A tile in the workspace's page always names its week: without one the calendar
      # answers with a stream that refreshes the window, which is the workspace, and the
      # tile would stay as it was (CalendarsController#show).
      def update_single_occurrence(occurrence_param)
        @calendars = writable_calendars
        occurrence_time = valid_occurrence_time(occurrence_param)
        return unless occurrence_time

        disallowed = disallowed_occurrence_fields
        if disallowed.any?
          render_occurrence_error(_("Can't change %{fields} for a single occurrence", fields: disallowed.join(", ")))
          return
        end

        permitted = occurrence_params(occurrence_time)
        @event.unsent_since = Time.current
        if @event.update_occurrence(occurrence_time, permitted, updated_by: current_user)
          PushEventJob.perform_later(@event.id, :update)
          @saved_occurrence = @event.occurrence_at(occurrence_time)

          respond_to do |format|
            format.html { redirect_to calendar_path_after_change, notice: _("Event updated successfully."), status: :see_other }
            format.json do
              @event = @saved_occurrence
              render :show
            end
          end
        else
          @occurrence = occurrence_param
          @occurrence_event = build_failed_occurrence(occurrence_time, permitted)

          respond_to do |format|
            format.html { render :edit, status: :unprocessable_entity }
            format.json { render json: { errors: @event.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def destroy_single_occurrence(occurrence_param)
        occurrence_time = valid_occurrence_time(occurrence_param)
        return unless occurrence_time

        @event.unsent_since = Time.current
        if @event.exclude_occurrence(occurrence_time, updated_by: current_user)
          PushEventJob.perform_later(@event.id, :update)
          @occurrence_deleted = true

          respond_to do |format|
            format.html { redirect_to calendar_path_after_change, notice: _("Event deleted successfully."), status: :see_other }
            format.json { head :no_content }
          end
        else
          respond_to do |format|
            format.html { redirect_to calendar_path_after_change, alert: @event.errors.full_messages.to_sentence, status: :see_other }
            format.json { render json: { errors: @event.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def valid_occurrence_time(occurrence_param)
        unless @event.is_recurring?
          render_occurrence_error(_("Event does not repeat"))
          return nil
        end

        time = @event.parse_occurrence_time(occurrence_param)
        unless time
          render_occurrence_error(_("Invalid occurrence"))
          return nil
        end

        time
      end

      def render_occurrence_error(message)
        respond_to do |format|
          format.html { redirect_to tool_calendar_path(@tool), alert: message, status: :see_other }
          format.json { render json: { errors: [ message ] }, status: :unprocessable_entity }
        end
      end

      def disallowed_occurrence_fields
        raw = params[:calendars_event]
        return [] unless raw.respond_to?(:key?)

        DISALLOWED_OCCURRENCE_FIELDS.select { |field| raw.key?(field) }
      end

      def build_failed_occurrence(occurrence_time, permitted)
        base = @event.occurrence_at(occurrence_time) || @event
        failed = @event.class.instantiate(@event.attributes)
        failed.assign_attributes(
          summary: permitted.key?(:summary) ? permitted[:summary] : base.summary,
          description: permitted.key?(:description) ? permitted[:description] : base.description,
          location: permitted.key?(:location) ? permitted[:location] : base.location,
          all_day: permitted.key?(:all_day) ? permitted[:all_day] : base.all_day?,
          start_time: permitted.key?(:start_time) ? permitted[:start_time] : base.starts_at,
          end_time: permitted.key?(:end_time) ? permitted[:end_time] : base.ends_at
        )
        failed.send(:pin_all_day_to_dates) if failed.all_day? && failed.starts_at.present? && failed.ends_at.present?
        @event.errors.each { |error| failed.errors.add(error.attribute, error.message) }
        failed
      end

      def occurrence_params(occurrence_time)
        permitted = params.require(:calendars_event).permit(:summary, :description, :location, :start_time, :end_time, :all_day)
        current_all_day = @event.occurrence_at(occurrence_time)&.all_day? || @event.all_day?
        normalize_form_all_day_dates(permitted, current_all_day: current_all_day)
      end

      def calendar_path_after_change
        param_name, asked, viewed = viewed_range
        target = @saved_occurrence || @event
        stay = @event.destroyed? || @occurrence_deleted ||
          (@event.is_recurring? && !@event.previously_new_record? && @saved_occurrence.nil?) ||
          (target.first_day..target.last_day).overlap?(viewed..viewed + 6)
        stay_on = asked || (viewed.iso8601 if in_a_tile_of_the_workspace?)

        if stay
          param_name == :start ? tool_calendar_path(@tool, start: stay_on) : tool_calendar_path(@tool, week_start: stay_on)
        elsif param_name == :start
          tool_calendar_path(@tool, start: target.first_day.iso8601)
        else
          tool_calendar_path(@tool, week_start: target.first_day.beginning_of_week(:monday))
        end
      end

      def viewed_range
        address = in_a_tile_of_the_workspace? ? tile_address : request.referer
        query = Rack::Utils.parse_query(URI.parse(address.to_s).query)
        if (asked = query["start"].presence)
          [ :start, asked, Date.parse(asked) ]
        elsif (asked = query["week_start"].presence)
          [ :week_start, asked, Date.parse(asked).beginning_of_week(:monday) ]
        elsif phone?
          [ :start, nil, Date.current ]
        else
          [ :week_start, nil, Date.current.beginning_of_week(:monday) ]
        end
      rescue URI::InvalidURIError, Date::Error
        [ :week_start, nil, Date.current.beginning_of_week(:monday) ]
      end

      def in_a_tile_of_the_workspace?
        tile? && sent_from_the_workspace?
      end

      def writable_calendars
        @calendar_account.calendars.enabled.writable.by_position
      end

      def default_calendar
        writable_calendars.find_by(is_default: true) ||
          writable_calendars.first
      end

      def find_calendar(calendar_id)
        @calendar_account.calendars.find(calendar_id)
      end

      # Events can only be added to, or moved to, an enabled calendar that the
      # server accepts writes to.
      def calendar_accepts_event?
        return true unless @event.new_record? || @event.calendar_id_changed?

        if @event.calendar.read_only?
          @event.errors.add(:calendar, _("is read-only"))
        elsif !@event.calendar.enabled?
          @event.errors.add(:calendar, _("is disabled"))
        end

        @event.errors.none?
      end

      # The edit form always sends the whole recurrence. An update without a
      # recurrence_frequency that moves the start or changes part of the
      # recurrence starts from the current recurrence, so the series is rebuilt
      # around the change instead of keeping a schedule for the old start.
      def partial_recurrence_update?
        @event.is_recurring? && !event_params.key?(:recurrence_frequency) &&
          (event_params.key?(:start_time) || event_params.keys.intersect?(RECURRENCE_FIELDS))
      end

      def event_params
        permitted = params.require(:calendars_event).permit(
          :calendar_id,
          :summary,
          :description,
          :location,
          :start_time,
          :end_time,
          :all_day,
          :status,
          :recurrence_frequency,
          :recurrence_interval,
          :recurrence_monthly_by,
          :recurrence_end_type,
          :recurrence_count,
          :recurrence_until,
          recurrence_days_of_week: [],
          reminders: []
        )
        normalize_form_all_day_dates(permitted, current_all_day: @event&.all_day? || false)
      end

      # The browser form's <input type="date"> sends bare dates for the first and last
      # day of an all-day event (inclusive). The JSON API keeps its documented behaviour
      # where a midnight end ends the event on the day before.
      def normalize_form_all_day_dates(permitted, current_all_day:)
        return permitted if request.format.json?

        all_day = permitted.key?(:all_day) ? ActiveModel::Type::Boolean.new.cast(permitted[:all_day]) : current_all_day
        return permitted unless all_day

        normalized = permitted.dup
        if normalized[:start_time].is_a?(String) && normalized[:start_time].match?(::Calendars::Event::ISO_DATE)
          normalized[:start_time] = "#{normalized[:start_time]} 00:00:00"
        end
        if normalized[:end_time].is_a?(String) && normalized[:end_time].match?(::Calendars::Event::ISO_DATE)
          normalized[:end_time] = "#{normalized[:end_time]} 23:59:59"
        end
        normalized
      end

      def parse_start_time(starts_at_param)
        if starts_at_param.present?
          Time.zone.parse(starts_at_param)
        else
          Time.current.beginning_of_hour + 1.hour
        end
      rescue ArgumentError
        Time.current.beginning_of_hour + 1.hour
      end

      def parse_end_time(starts_at_param, ends_at_param)
        if ends_at_param.present?
          Time.zone.parse(ends_at_param)
        elsif starts_at_param.present?
          Time.zone.parse(starts_at_param) + 1.hour
        else
          Time.current.beginning_of_hour + 2.hours
        end
      rescue ArgumentError
        Time.current.beginning_of_hour + 2.hours
      end

      def generate_uid
        "#{SecureRandom.uuid}@#{Rails.application.config.x.app.name.parameterize}"
      end

      def notify_event_created
        recipients = @tool.notifiable_users.where.not(id: current_user.id)
        return if recipients.none?

        CalendarEventCreatedNotifier.with(event: @event, creator: current_user, tool: @tool).deliver(recipients)
        recipients.each(&:prune_notifications!)
      end
    end
  end
end
