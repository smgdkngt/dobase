# frozen_string_literal: true

module Tools
  module Calendars
    class InvitesController < ApplicationController
      include ToolScoped

      allow_access_tokens
      before_action :set_calendar_account
      before_action :set_invite, only: :destroy

      # POST /tools/:tool_id/calendar/invites
      # Accept an invite and create event
      def create
        @invite = accessible_invites.find(params[:invite_id] || params[:id])

        unless @invite.method == "REQUEST" && !@invite.cancelled?
          respond_to do |format|
            format.html do
              alert = @invite.cancelled? ? _("This event has been cancelled.") : _("Only meeting requests can be added to a calendar.")
              redirect_to invite_mail_path, alert: alert
            end
            format.json do
              error = @invite.cancelled? ? "This event has been cancelled." : "Only meeting requests can be added to a calendar."
              render json: { error: error }, status: :unprocessable_entity
            end
          end
          return
        end

        @calendar = find_target_calendar

        if @calendar.nil? || @calendar.read_only? || !@calendar.enabled?
          error = if @calendar.nil?
            "No writable calendar available"
          elsif @calendar.read_only?
            "Calendar is read-only"
          else
            "Calendar is disabled"
          end
          respond_to do |format|
            format.html { redirect_to invite_mail_path, alert: _("Couldn't add it to %{name}: %{to_sentence}", name: @calendar&.name || @tool.name, to_sentence: error) }
            format.json { render json: { errors: [ error ] }, status: :unprocessable_entity }
          end
          return
        end

        # Nothing keeps a calendar from holding an event twice, so one that is there already is used:
        # the server's own copy as it is, one added from an earlier invitation with what this one says
        @event = @calendar.events.find_by(uid: @invite.uid) || @calendar.events.build(uid: @invite.uid)
        push = if @event.new_record?
          :create
        elsif ::Calendars::Invite.exists?(created_event_id: @event.id)
          @event.remote_href.present? ? :update : :create
        end

        if @event.persisted? && outdated?
          respond_to do |format|
            format.html { redirect_to invite_mail_path, alert: _("This invitation is no longer valid.") }
            format.json { render json: { error: "This invitation is no longer valid." }, status: :unprocessable_entity }
          end
          return
        end

        # An invitation for one occurrence changes that one, and leaves the rest of the series
        occurrences = @invite.revision[:occurrences] if push && @event.is_recurring? && @invite.revision[:occurrence_ids]
        moved = moved_before if push && !occurrences
        @event.assign_attributes(invite_attributes) if push && !occurrences

        @event.unsent_since = Time.current if push
        created = @event.new_record?
        if occurrences ? change_occurrences(occurrences) : save_with(moved)
          @invite.update!(
            status: "accepted",
            added_to_calendar: @calendar,
            created_event: @event
          )

          PushEventJob.perform_later(@event.id, push) if push
          # Back to the mail the invitation came in, which now says where it went. Not "back where you came
          # from": in the workspace that is the mail's tile, which is another tool than this calendar
          respond_to do |format|
            format.html do
              offer_undo tool_calendar_invite_acceptance_path(@tool, @invite), method: :delete,
                params: { token: ::Calendars::InviteAcceptance.token_for(@invite, created: created, user: current_user) }
              redirect_to invite_mail_path, notice: _("Added to %{name}: %{invite_when}.", name: @calendar.name, invite_when: helpers.invite_when(@invite))
            end
            format.json { render :show, status: :created }
          end
        else
          respond_to do |format|
            format.html { redirect_to invite_mail_path, alert: _("Couldn't add it to %{name}: %{to_sentence}", name: @calendar.name, to_sentence: @event.errors.full_messages.to_sentence) }
            format.json { render json: { errors: @event.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      # DELETE /tools/:tool_id/calendar/invites/:id
      # Decline an invite
      def destroy
        @invite.update!(status: "declined")
        respond_to do |format|
          format.html { redirect_to invite_mail_path, notice: _("Invite declined.") }
          format.json { render :show }
        end
      end

      private

      def set_calendar_account
        @calendar_account = @tool.calendar_account
        return if @calendar_account

        respond_to do |format|
          format.html { redirect_to new_tool_calendar_account_path(@tool), alert: _("Please configure your calendar account first.") }
          format.json { render json: { error: "Calendar account not configured" }, status: :not_found }
        end
      end

      def set_invite
        @invite = accessible_invites.find(params[:id])
      end

      # Invites arrive by mail, so they belong to whoever can open the mail tool
      # that received them. The calendar tool in the URL says nothing about that.
      def accessible_invites
        ::Calendars::Invite.joins(mail_message: :account)
          .where(mail_accounts: { tool_id: current_user.accessible_tools.select(:id) })
      end

      def invite_mail_path
        message = @invite.mail_message
        tool_mail_path(message.account.tool, message)
      end

      # Whether the event has what a later invitation said already
      def outdated?
        ::Calendars::Invite.accepted.where(created_event_id: @event.id).where.not(id: @invite.id)
          .any? { |other| (@invite.about_the_same?(other) || @invite.said_by_series?(other)) && @invite.older_than?(other) }
      end

      # The occurrences accepted by themselves that an invitation for the series leaves as they are: those
      # that are newer than it, and older ones it says nothing about while the series stays when it was
      def moved_before
        parsed = invite_recurrence
        return [] unless parsed[:is_recurring]

        same_times = @event.is_recurring? && @event.rrule == parsed[:rrule] && @event.starts_at == @invite.starts_at
        accepted = ::Calendars::Invite.accepted.where(created_event_id: @event.id).where.not(id: @invite.id).order(:updated_at)
        accepted.select { |other| other.revision[:occurrence_ids] }.flat_map do |other|
          stays = other.older_than?(@invite) ? same_times && !other.said_by_series?(@invite) : true
          stays ? other.revision[:occurrences] : []
        end
      end

      def save_with(moved)
        @event.transaction do
          next false unless @event.save

          # One the series doesn't have anymore has nowhere to go
          moved.to_a.each { |occurrence| change_occurrence(occurrence) || @event.errors.clear }
          true
        end
      end

      def change_occurrences(occurrences)
        @event.transaction do
          occurrences.all? { |occurrence| change_occurrence(occurrence) } || raise(ActiveRecord::Rollback)
        end
      end

      def change_occurrence(occurrence)
        changes = occurrence.except("recurrence_id").merge("summary" => occurrence["summary"].presence || @event.summary)
        @event.update_occurrence(@event.parse_occurrence_time(occurrence["recurrence_id"]), changes)
      end

      def invite_attributes
        {
          summary: @invite.summary.presence || ::Calendars::Event::UNTITLED,
          description: @invite.description,
          location: @invite.location,
          starts_at: @invite.starts_at,
          ends_at: @invite.ends_at,
          all_day: @invite.all_day,
          organizer_email: @invite.organizer_email,
          organizer_name: @invite.organizer_name,
          attendees: @invite.attendees,
          raw_icalendar: @invite.raw_icalendar,
          **invite_recurrence
        }
      end

      # An invitation to a series repeats like the series: the invite itself only holds the first occurrence,
      # so the rule, the skipped and the moved occurrences come from its iCalendar data, like a synced event's
      def invite_recurrence
        parsed = IcsParserService.new(@invite.raw_icalendar, time_zone: @invite.mail_message.account.tool.owner.timezone).parse
        parsed = {} unless parsed[:uid] == @invite.uid

        {
          is_recurring: parsed[:rrule].present?,
          rrule: parsed[:rrule],
          recurrence_schedule: parsed[:recurrence_schedule],
          recurrence_overrides: parsed[:recurrence_overrides] || []
        }
      end

      def find_target_calendar
        if params[:calendar_id].present?
          @calendar_account.calendars.find(params[:calendar_id])
        else
          @calendar_account.calendars.enabled.where(read_only: false).order(is_default: :desc, position: :asc).first ||
            @calendar_account.calendars.find_by(is_default: true) ||
            @calendar_account.calendars.enabled.first
        end
      end
    end
  end
end
