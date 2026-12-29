# frozen_string_literal: true

require "net/http"
require "nokogiri"
require "ostruct"
require "cgi"
require "icalendar"

class CaldavSyncService
  # What the server hands back about an event without the event itself changing
  SYNC_BOOKKEEPING_ATTRIBUTES = %w[etag remote_href raw_icalendar updated_at].freeze

  class ConnectionError < StandardError; end
  class AuthenticationError < StandardError; end
  class SyncError < StandardError; end
  # The server refused a change (403)
  class ForbiddenError < SyncError; end

  # Custom HTTP request classes for WebDAV methods
  class Propfind < Net::HTTPRequest
    METHOD = "PROPFIND"
    REQUEST_HAS_BODY = true
    RESPONSE_HAS_BODY = true
  end

  class Report < Net::HTTPRequest
    METHOD = "REPORT"
    REQUEST_HAS_BODY = true
    RESPONSE_HAS_BODY = true
  end

  class Proppatch < Net::HTTPRequest
    METHOD = "PROPPATCH"
    REQUEST_HAS_BODY = true
    RESPONSE_HAS_BODY = true
  end

  PROVIDER_PRESETS = {
    "fastmail" => {
      base_url: "https://caldav.fastmail.com",
      principal_path: "/dav/principals/user/%{username}/"
    },
    "icloud" => {
      base_url: "https://caldav.icloud.com",
      principal_path: "/%{username}/"
    },
    "nextcloud" => {
      base_url: nil, # User must provide
      principal_path: "/remote.php/dav/principals/users/%{username}/"
    },
    "google" => {
      base_url: "https://apidata.googleusercontent.com",
      principal_path: "/caldav/v2/%{username}/"
    }
  }.freeze

  # The WebDAV privileges (RFC 3744) that let a user add or change events in a calendar
  WRITE_PRIVILEGES = %w[all write write-content bind].freeze

  DAV_NAMESPACE = { "d" => "DAV:", "c" => "urn:ietf:params:xml:ns:caldav", "cs" => "http://calendarserver.org/ns/" }.freeze

  def initialize(calendar_account)
    @account = calendar_account
  end

  def discover_calendars
    return if @account.local?
    principal_url = discover_principal_url
    raise SyncError, "No CalDAV server found at this address. Check the CalDAV URL." unless principal_url

    calendar_home_url = discover_calendar_home(principal_url)
    raise SyncError, "The CalDAV server didn't say where its calendars are." unless calendar_home_url

    calendars = list_calendars(calendar_home_url)
    save_discovered_calendars(calendars)
  end

  # A calendar the server refuses doesn't hold up the others. When it refused them all nothing was
  # synced, and the sync fails with what the server said about the first.
  def sync_all_calendars
    return if @account.local?

    calendars = @account.calendars.enabled.with_address.to_a
    raise SyncError, "The account was changed since this sync began" unless account_unchanged?

    failures = calendars.filter_map do |calendar|
      sync_calendar(calendar)
      nil
    rescue SyncError => e
      Rails.logger.warn("Skipping calendar #{calendar.name} (#{calendar.id}): #{e.message}")
      e.message
    end

    raise SyncError, failures.first if calendars.any? && failures.size == calendars.size
  end

  # A calendar's first sync brings what it has, which is no news: its events are
  # heard (Event) from the next sync on
  def sync_calendar(calendar)
    return if @account.local?

    calendar.events.unsent.where(unsent_since: ..1.day.ago).each(&:take_back!)
    calendar.reload
    @written = Set.new

    if calendar.synced_at
      sync_events_of(calendar)
    else
      ::Event.suppress { sync_events_of(calendar) }
      calendar.update!(synced_at: Time.current)
    end
    send_what_waits(calendar)
  end

  # Changes the server didn't get while it was away or turned down the password, now that it answers
  def send_what_waits(calendar)
    calendar.events.unsent.where(unsent_since: ...10.minutes.ago).ids.each { |id| PushEventJob.perform_later(id, :update) }
  end

  def sync_events_of(calendar)
    if calendar.sync_token.present? && !ctag_changed?(calendar)
      delta_sync(calendar)
    else
      full_sync(calendar)
    end
  end

  def ctag_changed?(calendar)
    return true unless calendar.ctag.present?

    response = propfind(calendar.remote_url, depth: 0, body: Caldav::Xml.ctag)
    return true unless response.success?

    doc = Caldav::Xml.parse(response.body)
    server_ctag = doc.at_xpath("//*[local-name()='getctag']")&.text
    # The one request every sync makes, so a calendar doesn't stay read-only after the server opened it up
    note_write_access(calendar, doc)

    calendar.ctag != server_ctag
  end

  # Asks the server whether the user can change a calendar and remembers the answer:
  # true when it's read-only, false when it isn't, nil when the server doesn't say
  def refresh_write_access(calendar)
    return if calendar.local? || calendar.remote_url.blank?

    response = propfind(calendar.remote_url, depth: 0, body: Caldav::Xml.ctag)
    note_write_access(calendar, Caldav::Xml.parse(response.body)) if response.success?
  end

  def create_event(event)
    return if event.calendar.local?

    calendar = event.calendar
    ics_data = Caldav::EventIcalendar.new(event).to_ical
    url = url_for_new(event)

    response = put(url, ics_data)

    check_change!(response, "Failed to create event")

    event.update!(
      etag: response.headers["etag"]&.gsub('"', ""),
      remote_href: url
    )
  end

  def update_event(event)
    return if event.calendar.local?

    url = address_of(event) || url_for_new(event)
    ics_data = Caldav::EventIcalendar.new(event).to_ical

    response = with_current_etag(url, event.etag, insist: event.newest_here?) { |if_match| put(url, ics_data, if_match: if_match) }

    check_change!(response, "Failed to update event")

    event.update!(etag: response.headers["etag"]&.gsub('"', ""))
  end

  # Creates the event in the calendar it moved to, then deletes it from the one it was in. Its
  # remote_href and etag still belong to the old calendar until then.
  def move_event(event)
    return if event.calendar.local?

    old_href, old_etag = address_of(event), event.etag
    raise SyncError, "Event was changed on the server since it was moved here" if old_href && !event.newest_here? && changed_at?(old_href, old_etag)

    create_event(event)
    return if old_href.blank? || old_href == event.remote_href

    begin
      delete_resource(old_href, old_etag)
    rescue SyncError, ConnectionError => e
      # Trying the move again would lose track of the old copy, so it stays until someone deletes it
      Rails.logger.warn("Moved event #{event.uid}, but couldn't delete it from #{old_href}: #{e.message}")
    end
  end

  def delete_event(event)
    return if event.calendar.local?
    return if event.uid.blank? && address_of(event).nil?

    deleted = delete_resource(address_of(event) || url_for_new(event), event.etag)
    return if deleted || event.remote_href.present? || event.etag.blank?

    # The server had it, but its address was let go of (Account#forget_addresses) and it has another
    # name than its UID there. Left at that, the next sync would bring it back.
    found = address_by_uid(event)
    delete_resource(found, event.etag) if found
  end

  def update_calendar(calendar)
    return if calendar.local?
    return unless on_own_server?(calendar.remote_url)

    response = proppatch(calendar.remote_url, Caldav::Xml.calendar_proppatch(calendar))

    unless response.success?
      raise SyncError, "Failed to update calendar: #{response.status}"
    end
  end

  private

  # What a connection that can't be made, or that breaks, raises
  NETWORK_ERRORS = [ SystemCallError, SocketError, IOError, Timeout::Error, Net::ProtocolError,
                     Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError ].freeze

  def put(url, ics_data, if_match: nil)
    send_request(Net::HTTP::Put, url, body: ics_data, headers: { "Content-Type" => "text/calendar; charset=utf-8", "If-Match" => if_match })
  end

  # A request about one event, which follows no redirects. Network trouble raises
  # ConnectionError, which the jobs that send changes try again.
  def send_request(request_class, url, body: nil, headers: {})
    result_of(request_to(URI.parse(url), request_class, body, headers))
  rescue *NETWORK_ERRORS => e
    raise ConnectionError, "Connection failed: #{e.message}"
  end

  # Every request goes through here: its host is checked, also when the URL came from the
  # server's responses, and the connection goes to the addresses that were checked
  def request_to(uri, request_class, body, headers)
    begin
      addresses = RemoteHost.addresses!(uri.hostname)
    rescue RemoteHost::Forbidden => e
      raise ConnectionError, e.message
    end

    http = Net::HTTP.new(uri.hostname, uri.port)
    if uri.scheme == "https"
      http.use_ssl = true
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.cert_store = OpenSSL::X509::Store.new
      http.cert_store.set_default_paths
    end
    http.open_timeout = 10
    http.read_timeout = 30
    http.write_timeout = 30
    # Net::HTTP would repeat a PUT or DELETE by itself, with an etag the first one may have changed
    http.max_retries = 0

    request = request_class.new(uri.request_uri)
    request.basic_auth(@account.username, @account.password)
    headers.compact.each { |name, value| request[name] = value }
    request.body = body if body

    RemoteHost.start_http(http, addresses) { |connection| connection.request(request) }
  end

  # Named after its UID, which an invitation's sender wrote: nothing in it may lead elsewhere
  def url_for_new(event)
    calendar = event.calendar
    # Its address was let go of (Account#forget_addresses), or belongs to a server the account had
    # before. The next sync finds it again, so the jobs try again until then.
    raise ConnectionError, "#{calendar.name} wasn't found on the calendar server yet" unless on_own_server?(calendar.remote_url)

    "#{calendar.remote_url}#{ERB::Util.url_encode(event.uid).gsub("%40", "@")}.ics"
  end

  # Where the server said an event is
  def address_of(event)
    event.remote_href if on_own_server?(event.remote_href)
  end

  # Looked up among everything the calendar has, so only for an event that has no other way
  def address_by_uid(event)
    response = send_request(Report, event.calendar.remote_url, body: Caldav::Xml.calendar_query,
      headers: { "Content-Type" => "application/xml; charset=utf-8", "Depth" => "1" })
    check_change!(response, "Failed to look up event")

    href = parse_calendar_data_response(Caldav::Xml.parse(response.body)).find { |data| data[:uid] == event.uid }&.dig(:remote_url)
    href if on_own_server?(href)
  end

  # Whether an address is on a server of this account: the password goes along with whatever
  # is asked there. No server is, once the account has another than it was read with.
  def on_own_server?(url)
    return false if url.blank?

    @servers ||= [ @account.caldav_url, *@account.calendars.with_address.pluck(:remote_url) ].filter_map { |address| server_of(address) }
    server_of(url).in?(@servers) && account_unchanged?
  end

  # Whether the account still is what its password was read with (never from the job's query cache)
  def account_unchanged?
    Calendars::Account.uncached do
      Calendars::Account.exists?(id: @account.id, caldav_url: @account.caldav_url, username: @account.username)
    end
  end

  def server_of(url)
    uri = URI.parse(url)
    [ uri.scheme, uri.host&.downcase, uri.port ]
  rescue URI::Error
    nil
  end

  def result_of(response)
    OpenStruct.new(
      status: response.code.to_i,
      body: response.body,
      success?: response.is_a?(Net::HTTPSuccess),
      headers: response.each_header.to_h
    )
  end

  # Whether there was something to delete
  def delete_resource(href, etag)
    response = with_current_etag(href, etag) do |if_match|
      send_request(Net::HTTP::Delete, href, headers: { "If-Match" => if_match })
    end

    # 404: the event is gone already
    return false if response.status == 404

    check_change!(response, "Failed to delete event")
    true
  end

  # Sends a change for the version of an event that was synced last. A 412 means the event changed
  # on the server since. What someone just did here is the newer of the two, and dropping it would
  # undo it at the next sync (a deleted event comes back), so it's sent once more for the version
  # the server has now. An event that is gone from the server isn't brought back: the answer is then
  # what the server said when asked for its version.
  # A change that waited for the server for longer isn't the newest anymore, and is turned down (insist: false).
  def with_current_etag(url, etag, insist: true)
    response = yield(etag.present? ? %("#{etag}") : nil)
    return response unless response.status == 412 && insist

    current = send_request(Net::HTTP::Head, url)
    current.success? ? yield(current.headers["etag"].presence) : current
  end

  def changed_at?(url, etag)
    current = send_request(Net::HTTP::Head, url)
    return false unless current.success? && etag.present? && current.headers["etag"].present?

    current.headers["etag"].delete('"') != etag
  end

  # A server error may pass, so it counts as a connection error and the change is sent again later
  def check_change!(response, failure)
    return if response.success?
    raise AuthenticationError, Calendars::Account::AUTHENTICATION_FAILED if response.status == 401

    error = if response.status >= 500 then ConnectionError
    elsif response.status == 403 then ForbiddenError
    else SyncError
    end
    raise error, "#{failure}: #{response.status}"
  end

  def propfind(url, depth: 0, body: nil)
    make_webdav_request("PROPFIND", url, body, { "Depth" => depth.to_s })
  end

  def report(url, body)
    make_webdav_request("REPORT", url, body, { "Depth" => "1" })
  end

  def proppatch(url, body)
    make_webdav_request("PROPPATCH", url, body)
  end

  # Servers often redirect, from /.well-known/caldav in particular. Only redirects on the
  # same host are followed, so the account's credentials never go to another server.
  MAX_REDIRECTS = 3

  def make_webdav_request(method, url, body, extra_headers = {}, redirects: MAX_REDIRECTS)
    uri = URI.parse(url)
    request_class = case method.upcase
    when "PROPFIND" then Propfind
    when "REPORT" then Report
    when "PROPPATCH" then Proppatch
    else raise ArgumentError, "Unsupported WebDAV method: #{method}"
    end

    response = request_to(uri, request_class, body, { "Content-Type" => "application/xml; charset=utf-8" }.merge(extra_headers))

    if response.is_a?(Net::HTTPRedirection) && redirects.positive? && (location = same_host_location(uri, response["location"]))
      return make_webdav_request(method, location, body, extra_headers, redirects: redirects - 1)
    end

    # The same username and password get the same answer for every calendar
    raise AuthenticationError, Calendars::Account::AUTHENTICATION_FAILED if response.is_a?(Net::HTTPUnauthorized)

    result_of(response)
  end

  def same_host_location(uri, location)
    return if location.blank?

    target = uri.merge(location)
    target.to_s if target.is_a?(URI::HTTP) && target.host == uri.host && !(uri.scheme == "https" && target.scheme == "http")
  rescue URI::Error
    nil
  end

  # The CalDAV URL itself, or else the server's /.well-known/caldav (RFC 6764), so that
  # a server's plain address works too, as it does for Nextcloud
  def discover_principal_url
    principal_url_at(@account.caldav_url) || principal_url_at(well_known_url)
  end

  def well_known_url
    uri = URI.parse(@account.caldav_url)
    uri.merge("/.well-known/caldav").to_s unless uri.path.to_s.start_with?("/.well-known/")
  rescue URI::Error
    nil
  end

  def principal_url_at(url)
    return unless url

    response = propfind(url, depth: 0, body: Caldav::Xml.current_user_principal)
    return nil unless response.success?

    doc = Caldav::Xml.parse(response.body)
    # Use local-name() to handle default namespaces without prefixes
    href = doc.at_xpath("//*[local-name()='current-user-principal']/*[local-name()='href']")&.text
    return nil unless href

    resolve_url(href)
  end

  def discover_calendar_home(principal_url)
    response = propfind(principal_url, depth: 0, body: Caldav::Xml.calendar_home_set)
    return nil unless response.success?

    doc = Caldav::Xml.parse(response.body)
    href = doc.at_xpath("//*[local-name()='calendar-home-set']/*[local-name()='href']")&.text
    return nil unless href

    resolve_url(href)
  end

  def list_calendars(calendar_home_url)
    response = propfind(calendar_home_url, depth: 1, body: Caldav::Xml.calendars)
    return [] unless response.success?

    doc = Caldav::Xml.parse(response.body)
    calendars = []

    doc.xpath("//*[local-name()='response']").each do |resp|
      href = resp.at_xpath("*[local-name()='href']")&.text
      next unless href

      # Check if it's a calendar (has calendar component)
      resource_types = resp.xpath(".//*[local-name()='resourcetype']/*").map(&:name)
      next unless resource_types.include?("calendar")

      displayname = resp.at_xpath(".//*[local-name()='displayname']")&.text
      color = resp.at_xpath(".//*[local-name()='calendar-color']")&.text
      ctag = resp.at_xpath(".//*[local-name()='getctag']")&.text
      sync_token = resp.at_xpath(".//*[local-name()='sync-token']")&.text

      calendars << {
        remote_id: href,
        remote_url: resolve_url(href),
        name: displayname || File.basename(href),
        color: normalize_color(color),
        ctag: ctag,
        sync_token: sync_token,
        read_only: read_only_in(resp)
      }
    end

    calendars
  end

  # In one go with the question whether the account is still what was asked with: these are
  # the addresses its password goes to, and the server may have been changed while it answered
  def save_discovered_calendars(calendars)
    Calendars::Calendar.transaction do
      raise SyncError, "The account was changed while its calendars were looked for" unless account_unchanged?

      save_calendars(calendars)
    end
  end

  def save_calendars(calendars)
    default_listed = @account.calendars.exists?(is_default: true, remote_id: calendars.pluck(:remote_id))

    listed = calendars.map.with_index do |cal_data, index|
      calendar = @account.calendars.find_or_initialize_by(remote_id: cal_data[:remote_id])
      is_new = calendar.new_record?

      # Its ctag and sync-token are only kept once its events were read (full_sync): with the server's
      # of now, a new calendar would look as if nothing in it changed, and stay empty
      calendar.assign_attributes(
        remote_url: cal_data[:remote_url],
        name: is_new ? cal_data[:name] : calendar.name,
        color: is_new ? cal_data[:color] : calendar.color,
        position: is_new ? index : calendar.position,
        enabled: is_new ? true : calendar.enabled,
        is_default: default_listed && calendar.is_default,
        # A server that doesn't say what the user may do gets another try: a refused change marks it again
        read_only: cal_data[:read_only] || false
      )
      calendar.save!
      calendar
    end
    listed.find { |calendar| calendar.enabled? && !calendar.read_only? }&.update!(is_default: true) unless default_listed

    # Calendars of a server the account had before keep their events, but a new one would go nowhere
    @account.calendars.where(remote_url: [ nil, "" ]).update_all(read_only: true) if calendars.any?
  end

  def full_sync(calendar)
    # Only an event the server had before it was asked can have been deleted there. One that never
    # reached it (refused when it was pushed, or made while this sync runs) isn't in its answer either.
    # One with a change on its way, like a move to this calendar, isn't there yet.
    events = calendar.events.where.not(id: Calendars::Event.unsent)
    known_to_server = events.where.not(remote_href: [ nil, "" ]).or(events.where.not(etag: [ nil, "" ])).pluck(:id, :uid, :remote_href)
    # Asked before the events: what changes on the server while they are read then counts as new for the next sync
    state = sync_state(calendar)
    asked_at = Time.current

    response = report(calendar.remote_url, Caldav::Xml.calendar_query)

    if response.status == 404
      calendar.update!(enabled: false)
      Rails.logger.info("Calendar '#{calendar.name}' no longer exists on server, disabled.")
      return
    end

    raise SyncError, "The calendar server answered #{response.status} for #{calendar.name}" unless response.success?

    doc = Caldav::Xml.parse(response.body)
    events_data = parse_calendar_data_response(doc)

    kept = false
    synced_uids = events_data.map do |event_data|
      kept = true if save_event(calendar, event_data, asked_at: asked_at) == :kept
      event_data[:uid]
    end

    # Remove events that no longer exist on server. One whose address was let go of (Account#forget_addresses)
    # may be any of those that couldn't be read.
    removed_ids = known_to_server.reject do |_id, uid, href|
      synced_uids.include?(uid) || @unread_urls.include?(href) || (href.blank? && @unread_urls.any?)
    end.map(&:first)
    # Not one that was changed here since the server was asked
    calendar.events.where(id: removed_ids, unsent_since: nil).destroy_all if removed_ids.any?

    # With an event kept as it is here, the next sync reads the calendar whole again
    kept ||= calendar.events.unsent.exists?
    calendar.update!(kept ? { sync_token: nil, ctag: nil } : state) if state
  end

  def delta_sync(calendar)
    asked_at = Time.current
    response = report(calendar.remote_url, Caldav::Xml.sync_collection(calendar.sync_token))

    # If sync-token is invalid, fall back to full sync
    if response.status == 403 || response.status == 412
      calendar.update!(sync_token: nil)
      return full_sync(calendar)
    end

    raise SyncError, "The calendar server answered #{response.status} for #{calendar.name}" unless response.success?

    doc = Caldav::Xml.parse(response.body)

    # Process changed/new events
    doc.xpath("//*[local-name()='response']").each do |resp|
      href = resp.at_xpath("*[local-name()='href']")&.text
      status = resp.at_xpath(".//*[local-name()='status']")&.text

      if status&.include?("404")
        # Event was deleted. One changed here waits for what the server says to that change (Event#take_back!),
        # as in full_sync
        uid = extract_uid_from_href(href)
        calendar.events.where(uid: uid, unsent_since: nil).destroy_all if uid
      else
        # Event was created or updated
        calendar_data = resp.at_xpath(".//*[local-name()='calendar-data']")&.text
        etag = resp.at_xpath(".//*[local-name()='getetag']")&.text&.gsub('"', "")

        if calendar_data.present?
          parsed = parse_event(calendar_data)
          if parsed[:uid].present?
            save_event(calendar, parsed.merge(etag: etag, remote_url: resolve_url(href)), asked_at: asked_at)
          end
        end
      end
    end

    # Update sync token
    new_sync_token = doc.at_xpath("//*[local-name()='sync-token']")&.text
    calendar.update!(sync_token: new_sync_token) if new_sync_token.present?

    # TODO: Some CalDAV servers (like iCloud) don't report deletions in sync-collection
    # For now, skip verification as it's too slow with many events
    # verify_events_exist(calendar)
  end

  def verify_events_exist(calendar)
    # Only verify events created locally (pushed to server) - they have @app_name in UID
    # Events synced from server are authoritative and don't need verification
    uid_suffix = Rails.application.config.x.app.name.parameterize
    calendar.events.where("uid LIKE ?", "%@#{uid_suffix}").where.not(remote_href: nil).find_each do |event|
      next unless (href = address_of(event))

      response = send_request(Net::HTTP::Head, href)
      if response.status == 404
        Rails.logger.info("Event #{event.uid} no longer exists on server, deleting locally")
        event.destroy
      end
    end
  rescue StandardError => e
    # Don't fail the sync if verification fails
    Rails.logger.warn("Event verification failed: #{e.message}")
  end

  def parse_calendar_data_response(doc)
    events = []
    # Still on the server, so what is here of them stays
    @unread_urls = Set.new

    # Use local-name() to handle default namespaces without prefixes (e.g., iCloud)
    doc.xpath("//*[local-name()='response']").each do |resp|
      href = resp.at_xpath("*[local-name()='href']")&.text
      calendar_data = resp.at_xpath(".//*[local-name()='calendar-data']")&.text
      etag = resp.at_xpath(".//*[local-name()='getetag']")&.text&.gsub('"', "")

      next unless calendar_data.present?

      parsed = parse_event(calendar_data)
      unless parsed[:uid].present?
        @unread_urls << resolve_url(href)
        next
      end

      events << parsed.merge(etag: etag, remote_url: resolve_url(href))
    end

    events
  end

  # Times without a time zone are the calendar owner's local time
  def parse_event(calendar_data)
    IcsParserService.new(calendar_data, time_zone: @account.tool.owner.timezone).parse
  end

  # An event Dobase can't take is skipped, so it doesn't hold up the rest of the calendar,
  # and one changed here that the server doesn't have yet, or got after it was asked (asked_at), is
  # kept as it is here: its version would undo the change, and be sent back in its place.
  def save_event(calendar, event_data, asked_at: Time.current)
    event = calendar.events.find_by(uid: event_data[:uid])
    return :kept if event ? changed_here?(event, asked_at) : moved_away?(event_data[:uid], calendar)

    event ||= calendar.events.build(uid: event_data[:uid])

    event.syncing = true
    event.assign_attributes(
      summary: event_data[:summary].presence || Calendars::Event::UNTITLED,
      description: event_data[:description],
      location: event_data[:location],
      starts_at: event_data[:starts_at],
      ends_at: event_data[:ends_at],
      all_day: event_data[:all_day] || false,
      status: event_data[:status],
      organizer_email: event_data[:organizer_email],
      organizer_name: event_data[:organizer_name],
      attendees: event_data[:attendees] || [],
      is_recurring: event_data[:rrule].present?,
      rrule: event_data[:rrule],
      recurrence_schedule: event_data[:recurrence_schedule],
      recurrence_overrides: event_data[:recurrence_overrides],
      reminders: event_data[:reminders] || [],
      etag: event_data[:etag],
      remote_href: event_data[:remote_url],
      raw_icalendar: event_data[:raw_icalendar]
    )

    # A change that came in from the server was made somewhere else, by someone
    # we can't name, so it stops counting as the work of whoever touched it here
    event.updated_by_id = nil if event.persisted? && (event.changed - SYNC_BOOKKEEPING_ATTRIBUTES).any?

    saved = event.save
    event.syncing = false
    (@written ||= Set.new) << event.id if saved
    return if saved

    Rails.logger.warn("Skipping event #{event.uid} in calendar #{calendar.id}: #{event.errors.full_messages.to_sentence}")
    # Left among the calendar's events, the unsaved event would fail the calendar's next save
    calendar.events.reset
  end

  # A server can have an event twice: what this sync wrote itself isn't a change made here
  def changed_here?(event, asked_at)
    event.unsent? || (event.updated_at > asked_at && !@written&.include?(event.id))
  end

  # Moved to another calendar here, which the server didn't hear yet
  def moved_away?(uid, calendar)
    Calendars::Event.unsent.where(uid: uid, calendar_id: @account.calendars.select(:id)).any? { |moved| moved.calendar_left == calendar }
  end

  def sync_state(calendar)
    response = propfind(calendar.remote_url, depth: 0, body: Caldav::Xml.sync_token)
    return unless response.success?

    doc = Caldav::Xml.parse(response.body)
    sync_token = doc.at_xpath("//*[local-name()='sync-token']")&.text
    ctag = doc.at_xpath("//*[local-name()='getctag']")&.text

    note_write_access(calendar, doc)
    { sync_token: sync_token, ctag: ctag }
  end

  def note_write_access(calendar, doc)
    read_only = read_only_in(doc)
    calendar.update!(read_only: read_only) unless read_only.nil? || read_only == calendar.read_only
    read_only
  end

  # Whether the privileges the server lists for the user (current-user-privilege-set, where the
  # server found that property) leave out changing the calendar. Nil when it lists none.
  def read_only_in(node)
    found = "*[local-name()='propstat'][*[local-name()='status'][contains(text(), ' 200')]]"
    privileges = node.xpath(".//#{found}//*[local-name()='current-user-privilege-set']/*[local-name()='privilege']/*").map(&:name)
    return if privileges.empty?

    !privileges.intersect?(WRITE_PRIVILEGES)
  end

  # A stored calendar object: no METHOD, which RFC 4791 (4.1) doesn't allow there
  # and some servers reject. Invites carry their own ICS.

  # Without the tzid, icalendar writes the time without its Z, which calendars read as local time

  # Dobase doesn't edit the occurrences a synced series skips (EXDATE) or adds (RDATE), nor the
  # ones changed on their own (a VEVENT with a RECURRENCE-ID), so they're sent back as they came,
  # with the time zones they use. Once the series starts at another time they no longer fit.

  UNESCAPED_IN_HREF = /[^-_.!~*'()a-zA-Z\d;\/?:@&=+$,\[\]%]/

  # The address a server names in a response, which is usually only a path: taken from the account's
  # address, so with its port (Radicale's 5232, a Nextcloud on 8443). Another host, as iCloud names for
  # its calendars, is checked like every host when it's contacted.
  def resolve_url(href)
    return if href.blank?

    base = URI.parse(@account.caldav_url)
    target = begin
      base.merge(href.strip)
    rescue URI::InvalidURIError
      # Some servers leave spaces and the like in their paths as they are. What is escaped already stays.
      base.merge(URI::RFC2396_PARSER.escape(href.strip, UNESCAPED_IN_HREF))
    end
    raise SyncError, "The CalDAV server pointed at an address that isn't a web address: #{href}" unless target.is_a?(URI::HTTP)

    target.to_s
  rescue URI::Error
    raise SyncError, "The CalDAV server pointed at an address that can't be read: #{href}"
  end

  def normalize_color(color)
    return nil unless color.present?
    # Remove alpha channel if present (e.g., #FF5500FF -> #FF5500)
    color.gsub(/^(#[0-9A-Fa-f]{6})[0-9A-Fa-f]{2}$/, '\1')
  end

  def extract_uid_from_href(href)
    return nil unless href
    # Extract UID from path like /calendars/user/calendar/event-uid.ics
    match = href.match(/([^\/]+)\.ics$/)
    return nil unless match
    # URL-decode the UID (e.g., %40 -> @)
    CGI.unescape(match[1])
  end

  # XML request bodies
end
