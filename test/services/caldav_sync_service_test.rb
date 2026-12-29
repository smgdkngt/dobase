# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

class CaldavSyncServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @account = calendars_accounts(:icloud_account)
    @service = CaldavSyncService.new(@account)

    # Disable external requests by default
    WebMock.disable_net_connect!
  end

  teardown do
    WebMock.allow_net_connect!
  end

  # Calendar discovery tests

  test "discover_calendars finds and saves calendars" do
    # Stub the full discovery chain
    stub_request(:propfind, @account.caldav_url)
      .to_return(status: 207, body: principal_response)

    stub_request(:propfind, "https://caldav.icloud.com/123456789/principal/")
      .to_return(status: 207, body: calendar_home_response)

    stub_request(:propfind, "https://caldav.icloud.com/123456789/calendars/")
      .to_return(status: 207, body: calendars_list_response)

    initial_count = @account.calendars.count

    @service.discover_calendars

    # Should have created new calendars (the fixture already has some)
    assert @account.calendars.count >= initial_count
  end

  test "server responses can't pull local files in through XML entities" do
    Tempfile.create("caldav-secret") do |file|
      file.write("very-secret-value")
      file.flush
      stub_request(:propfind, "https://caldav.icloud.com/123456789/calendars/").to_return(status: 207, body: <<~XML)
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE d:multistatus [<!ENTITY secret SYSTEM "file://#{file.path}">]>
        <d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
          <d:response>
            <d:href>/123456789/calendars/leak/</d:href>
            <d:propstat>
              <d:prop>
                <d:resourcetype><d:collection/><c:calendar/></d:resourcetype>
                <d:displayname>&secret;</d:displayname>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
          </d:response>
        </d:multistatus>
      XML

      calendars = @service.send(:list_calendars, "https://caldav.icloud.com/123456789/calendars/")

      assert_equal [ "/123456789/calendars/leak/" ], calendars.map { |calendar| calendar[:remote_id] }
      assert_not_includes calendars.inspect, "very-secret-value"
    end
  end

  test "discover_calendars preserves existing calendar sync_token" do
    existing = calendars_calendars(:personal)
    original_sync_token = existing.sync_token
    original_ctag = existing.ctag

    stub_request(:propfind, @account.caldav_url)
      .to_return(status: 207, body: principal_response)

    stub_request(:propfind, "https://caldav.icloud.com/123456789/principal/")
      .to_return(status: 207, body: calendar_home_response)

    stub_request(:propfind, "https://caldav.icloud.com/123456789/calendars/")
      .to_return(status: 207, body: calendars_list_response(remote_id: existing.remote_id))

    @service.discover_calendars

    existing.reload
    assert_equal original_sync_token, existing.sync_token
    assert_equal original_ctag, existing.ctag
  end

  test "looking for calendars again leaves the default calendar as it was, also when a new one is listed first" do
    personal = calendars_calendars(:personal)
    stub_discovery(calendars_list_response(remote_id: personal.remote_id))
    @service.discover_calendars
    assert personal.reload.is_default?

    listed = calendars_list_response(remote_id: personal.remote_id)[/<d:response>.*<\/d:response>/m]
    stub_discovery(calendars_list_response.sub("</d:multistatus>", "#{listed}</d:multistatus>"))
    @service.discover_calendars
    assert @account.calendars.exists?(remote_id: "/123456789/calendars/new-personal/")
    assert_equal [ personal ], @account.calendars.where(is_default: true).to_a
  end

  test "after a change of server new events go to a calendar of the new one, and the old events stay" do
    @account.update!(caldav_url: "https://new.example.com/", password: "typed-again")
    stub_discovery(calendars_list_response, at: "https://new.example.com")

    assert_no_difference(-> { Calendars::Event.count }) do
      2.times { CaldavSyncService.new(@account.reload).discover_calendars }
    end

    found = @account.calendars.find_by!(remote_id: "/123456789/calendars/new-personal/")
    assert_equal [ found ], @account.calendars.enabled.writable.to_a
    assert_equal [ found ], @account.calendars.where(is_default: true).to_a

    # Back on the server from before, its calendar takes events again
    @account.reload.update!(caldav_url: "https://caldav.icloud.com/", password: "typed-again")
    personal = calendars_calendars(:personal)
    stub_discovery(calendars_list_response(remote_id: personal.remote_id))
    CaldavSyncService.new(@account.reload).discover_calendars
    assert_equal [ personal ], @account.calendars.enabled.writable.where(is_default: true).to_a
  end

  test "an account without a default calendar gets one that takes events" do
    personal, work = calendars_calendars(:personal), calendars_calendars(:work)
    @account.calendars.update_all(is_default: false)
    personal.update!(enabled: false)
    listed = [ personal, work ].map { |calendar| calendars_list_response(remote_id: calendar.remote_id)[/<d:response>.*<\/d:response>/m] }
    stub_discovery(calendars_list_response.sub(/<d:response>.*<\/d:response>/m, listed.join))

    @service.discover_calendars

    assert_equal [ work ], @account.calendars.where(is_default: true).to_a
    assert_not personal.reload.enabled?
  end

  test "a server that lists no calendars leaves the ones here writable" do
    @account.update!(username: "someone", password: "typed-again")
    stub_discovery(empty_multistatus_response)

    CaldavSyncService.new(@account.reload).discover_calendars

    assert_not calendars_calendars(:personal).read_only?
  end

  test "discover_calendars raises error when principal not found" do
    stub_request(:propfind, @account.caldav_url)
      .to_return(status: 207, body: empty_multistatus_response)
    stub_request(:propfind, "https://caldav.icloud.com/.well-known/caldav").to_return(status: 404)

    error = assert_raises(CaldavSyncService::SyncError) do
      @service.discover_calendars
    end
    assert_equal "No CalDAV server found at this address. Check the CalDAV URL.", error.message
  end

  test "discover_calendars finds the server through its well-known address" do
    @account.update!(caldav_url: "https://cloud.example.com/", password: "typed-again")
    stub_request(:propfind, "https://cloud.example.com/").to_return(status: 207, body: empty_multistatus_response)
    stub_request(:propfind, "https://cloud.example.com/.well-known/caldav")
      .to_return(status: 301, headers: { "Location" => "/remote.php/dav/" })
    stub_request(:propfind, "https://cloud.example.com/remote.php/dav/").to_return(status: 207, body: principal_response)
    stub_request(:propfind, "https://cloud.example.com/123456789/principal/").to_return(status: 207, body: calendar_home_response)
    calendars = stub_request(:propfind, "https://cloud.example.com/123456789/calendars/").to_return(status: 207, body: calendars_list_response)

    CaldavSyncService.new(@account).discover_calendars

    assert_requested calendars
  end

  # An owner could point the account at a server of their own, let it name its calendars, and
  # put the address back: the next password someone typed went to those calendars too
  test "another server or username lets go of every address the one before gave" do
    calendar, event = calendars_calendars(:personal), calendars_events(:meeting)
    event.update_columns(calendar_id: calendar.id, remote_href: "#{calendar.remote_url}meeting.ics", etag: "kept")
    address = @account.caldav_url

    [ { caldav_url: "https://elsewhere.example.net/" }, { caldav_url: address }, { username: "someone" } ].each do |settings|
      calendar.update_columns(remote_url: "https://elsewhere.example.net/planted/", ctag: "1", sync_token: "2")
      event.update_columns(remote_href: "https://elsewhere.example.net/planted/meeting.ics")
      @account.update!(**settings, password: "typed-again")

      assert_equal [ nil, nil, nil ], calendar.reload.then { [ _1.remote_url, _1.ctag, _1.sync_token ] }
      assert_equal [ nil, "kept" ], event.reload.then { [ _1.remote_href, _1.etag ] }
    end

    elsewhere = stub_request(:any, /elsewhere/)
    service = CaldavSyncService.new(@account.reload)
    service.sync_all_calendars
    assert_raises(CaldavSyncService::ConnectionError) { service.create_event(event) }
    assert_raises(CaldavSyncService::ConnectionError) { service.update_event(event) }
    assert_not_requested elsewhere
  end

  # The job holds the account as it was; the calendars it reads are already the new server's
  test "a sync that began before the server was changed doesn't send the old password to the new one" do
    @account.password
    Calendars::Account.find(@account.id).update!(caldav_url: "https://new.example.com/", password: "typed-again")
    @account.calendars.update_all(remote_url: "https://new.example.com/personal/")
    new_server = stub_request(:any, /new\.example\.com/)

    assert_raises(CaldavSyncService::SyncError) { @service.sync_all_calendars }
    @service.update_calendar(calendars_calendars(:personal).reload)
    assert_raises(CaldavSyncService::ConnectionError) { @service.create_event(calendars_events(:meeting)) }
    assert_not_requested new_server
  end

  test "calendars found while the account's server was changed aren't saved" do
    stub_request(:propfind, @account.caldav_url).to_return(status: 207, body: principal_response)
    stub_request(:propfind, "https://caldav.icloud.com/123456789/principal/").to_return(status: 207, body: calendar_home_response)
    stub_request(:propfind, "https://caldav.icloud.com/123456789/calendars/").to_return do
      Calendars::Account.find(@account.id).update!(caldav_url: "https://new.example.com/", password: "typed-again")
      { status: 207, body: calendars_list_response }
    end

    assert_no_difference -> { @account.calendars.count } do
      assert_raises(CaldavSyncService::SyncError) { @service.discover_calendars }
    end
    assert_empty Calendars::Calendar.where(calendar_account_id: @account.id).where.not(remote_url: nil)
  end

  test "an event with an address on a server that isn't the account's is never sent there" do
    calendar, event = calendars_calendars(:personal), calendars_events(:meeting)
    event.update_columns(calendar_id: calendar.id, remote_href: "https://elsewhere.example.net/meeting.ics")
    elsewhere = stub_request(:any, /elsewhere/)
    own = stub_request(:put, "#{calendar.remote_url}#{event.uid}.ics").to_return(status: 204)

    own_deletion = stub_request(:delete, "#{calendar.remote_url}#{event.uid}.ics").to_return(status: 404)

    @service.delete_event(event.reload)
    @service.update_event(event)

    assert_requested own
    assert_requested own_deletion
    assert_not_requested elsewhere
  end

  test "discovery doesn't follow a redirect to another host" do
    @account.update!(caldav_url: "https://cloud.example.com/", password: "typed-again")
    stub_request(:propfind, "https://cloud.example.com/").to_return(status: 207, body: empty_multistatus_response)
    stub_request(:propfind, "https://cloud.example.com/.well-known/caldav")
      .to_return(status: 307, headers: { "Location" => "https://elsewhere.example.net/dav/" })
    elsewhere = stub_request(:propfind, "https://elsewhere.example.net/dav/")

    assert_raises(CaldavSyncService::SyncError) { CaldavSyncService.new(@account).discover_calendars }
    assert_not_requested elsewhere
  end

  test "a redirect from https to http isn't followed: the password would go unencrypted" do
    @account.update_columns(caldav_url: "https://cloud.example.com/")
    stub_request(:propfind, "https://cloud.example.com/").to_return(status: 307, headers: { "Location" => "http://cloud.example.com/dav/" })
    stub_request(:propfind, "https://cloud.example.com/.well-known/caldav").to_return(status: 404)
    unencrypted = stub_request(:propfind, "http://cloud.example.com/dav/").to_return(status: 404)

    assert_raises(CaldavSyncService::SyncError) { CaldavSyncService.new(@account).discover_calendars }
    assert_not_requested unencrypted
  end

  # The UID of an invitation is whatever its sender wrote
  test "an event's UID never leads out of its calendar" do
    calendar = calendars_calendars(:personal)
    put = nil
    stub_request(:put, /.*/).to_return { |request| put = request.uri.to_s; { status: 201, headers: { "ETag" => '"etag"' } } }
    { "../work/a?b#c d" => "..%2Fwork%2Fa%3Fb%23c%20d", "%2e%2e/é" => "%252e%252e%2F%C3%A9", "plain-1_2.3~4@example.com" => "plain-1_2.3~4@example.com" }.each do |uid, name|
      event = calendar.events.create!(uid: uid, summary: "Invited", starts_at: 1.hour.from_now, ends_at: 2.hours.from_now)

      @service.create_event(event)

      assert_equal "#{calendar.remote_url}#{name}.ics", event.reload.remote_href
      assert put.present?
    end
  end

  test "a server on a port of its own is found, and its calendars and events are at that port" do
    @account.update!(caldav_url: "https://dav.example.com:5232/", password: "typed-again")
    stub_request(:propfind, "https://dav.example.com:5232/").to_return(status: 207, body: principal_response)
    stub_request(:propfind, "https://dav.example.com:5232/123456789/principal/").to_return(status: 207, body: calendar_home_response)
    stub_request(:propfind, "https://dav.example.com:5232/123456789/calendars/").to_return(status: 207, body: calendars_list_response)
    service = CaldavSyncService.new(@account)

    service.discover_calendars

    calendar = @account.calendars.find_by!(remote_id: "/123456789/calendars/new-personal/")
    assert_equal "https://dav.example.com:5232/123456789/calendars/new-personal/", calendar.remote_url

    calendar.update!(sync_token: nil, ctag: nil)
    stub_request(:report, calendar.remote_url).to_return(status: 207, body: calendar_query_response([ { uid: "lunch", summary: "Lunch" } ]))
    stub_request(:propfind, calendar.remote_url).to_return(status: 207, body: sync_token_response)
    service.sync_calendar(calendar)

    assert_equal "https://dav.example.com:5232/calendars/lunch.ics", calendar.events.find_by!(uid: "lunch").remote_href
  end

  test "a path the server left a space in still makes an address" do
    assert_equal "https://caldav.icloud.com/calendars/Team%20events/lunch%40example.com.ics",
      @service.send(:resolve_url, "/calendars/Team events/lunch%40example.com.ics")
  end

  test "an address the server gives in full is used as it is, as iCloud does for its calendars" do
    stub_request(:propfind, @account.caldav_url).to_return(status: 207, body: principal_response)
    stub_request(:propfind, "https://caldav.icloud.com/123456789/principal/")
      .to_return(status: 207, body: calendar_home_response.sub("/123456789/calendars/", "https://p42-caldav.icloud.com:443/123456789/calendars/"))
    listed = stub_request(:propfind, "https://p42-caldav.icloud.com/123456789/calendars/").to_return(status: 207, body: calendars_list_response)

    @service.discover_calendars

    assert_requested listed
  end

  test "an address the server gives in full isn't followed to a local address, nor one that isn't a web address" do
    stub_request(:propfind, @account.caldav_url).to_return(status: 207, body: principal_response)
    home = stub_request(:propfind, "https://caldav.icloud.com/123456789/principal/")

    home.to_return(status: 207, body: calendar_home_response.sub("/123456789/calendars/", "http://127.0.0.1:5232/calendars/"))
    error = assert_raises(CaldavSyncService::ConnectionError) { @service.discover_calendars }
    assert_match "local address", error.message

    home.to_return(status: 207, body: calendar_home_response.sub("/123456789/calendars/", "//localhost:5232/calendars/"))
    assert_raises(CaldavSyncService::ConnectionError) { @service.discover_calendars }

    home.to_return(status: 207, body: calendar_home_response.sub("/123456789/calendars/", "file:///etc/passwd"))
    assert_raises(CaldavSyncService::SyncError) { @service.discover_calendars }
  end

  test "discover_calendars learns from the server which calendars the user can't change" do
    writable = calendars_calendars(:personal)
    writable.update!(read_only: true)
    stub_request(:propfind, @account.caldav_url).to_return(status: 207, body: principal_response)
    stub_request(:propfind, "https://caldav.icloud.com/123456789/principal/").to_return(status: 207, body: calendar_home_response)
    listing = stub_request(:propfind, "https://caldav.icloud.com/123456789/calendars/").with(body: /current-user-privilege-set/)

    listing.to_return(status: 207, body: calendars_list_response(remote_id: "/123456789/calendars/holidays/", privileges: %w[read read-current-user-privilege-set]))
    @service.discover_calendars
    listing.to_return(status: 207, body: calendars_list_response(remote_id: writable.remote_id, privileges: %w[read write write-content bind unbind]))
    @service.discover_calendars

    assert @account.calendars.find_by!(remote_id: "/123456789/calendars/holidays/").read_only?
    assert_not writable.reload.read_only?
  end

  test "a sync someone asked for gives a read-only calendar another try when the server doesn't say what the user may do" do
    calendar = calendars_calendars(:personal)
    calendar.update!(read_only: true)
    stub_request(:propfind, @account.caldav_url).to_return(status: 207, body: principal_response)
    stub_request(:propfind, "https://caldav.icloud.com/123456789/principal/").to_return(status: 207, body: calendar_home_response)
    stub_request(:propfind, "https://caldav.icloud.com/123456789/calendars/").to_return(status: 207, body: calendars_list_response(remote_id: calendar.remote_id))

    @service.discover_calendars

    assert_not calendar.reload.read_only?
  end

  test "every sync checks whether the user can change the calendar" do
    calendar = calendars_calendars(:personal)
    calendar.update!(read_only: true)
    checked = stub_request(:propfind, calendar.remote_url).with(body: /current-user-privilege-set/)
    stub_request(:report, calendar.remote_url).to_return(status: 207, body: delta_sync_response(calendar.sync_token, [], []))

    # A server that doesn't say leaves the calendar as it was
    checked.to_return(status: 207, body: ctag_response(calendar.ctag))
    @service.sync_calendar(calendar)
    assert calendar.reload.read_only?

    checked.to_return(status: 207, body: ctag_response(calendar.ctag, privileges: %w[read write]))
    @service.sync_calendar(calendar)
    assert_not calendar.reload.read_only?

    checked.to_return(status: 207, body: ctag_response(calendar.ctag, privileges: %w[read]))
    @service.sync_calendar(calendar)
    assert calendar.reload.read_only?
  end

  # Sync tests

  test "sync_calendar performs full sync when no sync_token" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil)

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([]))

    stub_request(:propfind, calendar.remote_url)
      .to_return(status: 207, body: sync_token_response)

    @service.sync_calendar(calendar)

    calendar.reload
    assert_not_nil calendar.sync_token
  end

  test "sync_calendar performs delta sync when sync_token present and ctag unchanged" do
    calendar = calendars_calendars(:personal)
    original_events_count = calendar.events.count

    # ctag unchanged - stub the ctag check
    stub_request(:propfind, calendar.remote_url)
      .to_return(status: 207, body: ctag_response(calendar.ctag))

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: delta_sync_response(calendar.sync_token, [], []))

    @service.sync_calendar(calendar)

    # Events count should remain the same (no changes from server)
    assert_equal original_events_count, calendar.events.count
  end

  test "sync_calendar performs full sync when ctag changed" do
    calendar = calendars_calendars(:personal)
    old_ctag = calendar.ctag
    calendar.update!(sync_token: "old-token")

    # First stub: ctag check returns different ctag
    stub_request(:propfind, calendar.remote_url)
      .to_return(
        { status: 207, body: ctag_response("new-different-ctag") },
        { status: 207, body: sync_token_response }
      )

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([]))

    @service.sync_calendar(calendar)

    calendar.reload
    assert_not_equal old_ctag, calendar.ctag
  end

  test "full_sync creates new events" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil)
    calendar.events.destroy_all

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([
        { uid: "new-event-1", summary: "New Event 1" },
        { uid: "new-event-2", summary: "New Event 2" }
      ]))

    stub_request(:propfind, calendar.remote_url)
      .to_return(status: 207, body: sync_token_response)

    assert_difference -> { calendar.events.count }, 2 do
      @service.sync_calendar(calendar)
    end

    assert calendar.events.exists?(uid: "new-event-1")
    assert calendar.events.exists?(uid: "new-event-2")
  end

  test "a change from the server stops counting as the work of whoever touched it here" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil)
    calendar.events.destroy_all
    mine = calendar.events.create!(
      uid: "mine", summary: "Lunch",
      starts_at: 1.hour.from_now, ends_at: 2.hours.from_now,
      created_by: users(:one), updated_by: users(:one)
    )

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: "mine", summary: "Lunch, moved" } ]))
    stub_request(:propfind, calendar.remote_url)
      .to_return(status: 207, body: sync_token_response)

    @service.sync_calendar(calendar)

    assert_equal "Lunch, moved", mine.reload.summary
    assert_nil mine.updated_by_id
  end

  test "a change made here while the sync reads the calendar stays, and is what goes to the server" do
    calendar, event = calendar_with_meeting
    stub_request(:report, calendar.remote_url).to_return do
      Calendars::Event.find(event.id).update!(summary: "Moved to room B", unsent_since: Time.current)
      { status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Team Meeting" } ]) }
    end

    # However many syncs come before it is sent
    2.times { @service.sync_calendar(calendar) && @account.mark_synced! }
    assert_equal "Moved to room B", event.reload.summary

    sent = stub_request(:put, event.remote_href).with(body: /Moved to room B/).to_return(status: 204)
    PushEventJob.perform_now(event.id, :update)
    assert_requested sent
    assert_nil event.reload.unsent_since
  end

  test "a change that reaches the server while the sync reads isn't undone by what was read" do
    calendar, event = calendar_with_meeting
    event.update!(summary: "Moved to room B", unsent_since: Time.current)
    stub_request(:put, event.remote_href).to_return(status: 204, headers: { "ETag" => '"new"' })
    stub_request(:report, calendar.remote_url).to_return do
      PushEventJob.perform_now(event.id, :update)
      { status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Team Meeting" } ]) }
    end

    @service.sync_calendar(calendar)
    assert_equal [ "Moved to room B", nil ], [ event.reload.summary, event.unsent_since ]
    assert_nil calendar.reload.ctag, "the next sync reads the calendar whole again"
  end

  test "an event on its way to another calendar isn't taken for one that was deleted there" do
    calendar, event = calendar_with_meeting
    work = calendars_calendars(:work)
    work.update!(sync_token: nil, ctag: nil)
    stub_request(:propfind, work.remote_url).to_return(status: 207, body: sync_token_response)
    stub_request(:report, work.remote_url).to_return(status: 207, body: calendar_query_response([]))
    event.update!(calendar: work, unsent_since: Time.current)

    @service.sync_calendar(work)
    assert_equal work, event.reload.calendar
  end

  test "a change the server turned down makes way for what the server has" do
    calendar, event = calendar_with_meeting
    event.update!(summary: "Refused", unsent_since: Time.current)
    calendar.update!(sync_token: "token", ctag: "ctag-updated")
    stub_request(:put, event.remote_href).to_return(status: 409)
    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Team Meeting" } ]))

    PushEventJob.perform_now(event.id, :update)
    @service.sync_calendar(calendar.reload)
    assert_equal "Team Meeting", event.reload.summary
  end

  [ 403, 409 ].each do |status|
    test "a move the server turned down with #{status} goes back to the calendar it came from" do
      calendar, event = calendar_with_meeting
      work = calendars_calendars(:work)
      stub_request(:propfind, work.remote_url).to_return(status: 207, body: sync_token_response)
      stub_request(:report, work.remote_url).to_return(status: 207, body: calendar_query_response([]))
      stub_request(:report, calendar.remote_url)
        .to_return(status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Team Meeting" } ]))
      stub_request(:put, /work/).to_return(status: status)
      event.update!(calendar: work, unsent_since: Time.current)

      PushEventJob.perform_now(event.id, :move)
      [ work, calendar ].each { |each| @service.sync_calendar(each.reload) }
      assert_equal calendar, event.reload.calendar
      assert_equal 1, Calendars::Event.where(uid: event.uid).count
    end
  end

  test "an event on its way to another calendar isn't read a second time in the one it left, and is back there after a day" do
    calendar, event = calendar_with_meeting
    work = calendars_calendars(:work)
    stub_request(:propfind, work.remote_url).to_return(status: 207, body: sync_token_response)
    stub_request(:report, work.remote_url).to_return(status: 207, body: calendar_query_response([]))
    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Team Meeting" } ]))
    event.update!(calendar: work, unsent_since: Time.current)

    2.times { [ calendar, work ].each { |each| @service.sync_calendar(each.reload) } }
    assert_equal [ [ event.id, work.id ] ], Calendars::Event.where(uid: event.uid).pluck(:id, :calendar_id)

    travel 25.hours do
      2.times { [ calendar, work ].each { |each| @service.sync_calendar(each.reload) } }
      assert_equal [ [ event.id, calendar.id ] ], Calendars::Event.where(uid: event.uid).pluck(:id, :calendar_id)
    end
  end

  test "an event changed here and deleted on the server goes once the server turned the change down, however it was read" do
    calendar, event = calendar_with_meeting
    calendar.update!(sync_token: "token", ctag: "ctag-updated")
    event.update!(summary: "Moved to room B", unsent_since: Time.current)
    stub_request(:report, calendar.remote_url).with(body: /sync-collection/).to_return(status: 207, body: delta_sync_response("token", [ event.uid ], []))
    stub_request(:report, calendar.remote_url).with(body: /calendar-query/).to_return(status: 207, body: calendar_query_response([]))

    @service.sync_calendar(calendar)
    calendar.update!(ctag: nil)
    @service.sync_calendar(calendar)
    assert_equal "Moved to room B", event.reload.summary

    stub_request(:put, event.remote_href).to_return(status: 412)
    stub_request(:head, event.remote_href).to_return(status: 404)
    PushEventJob.perform_now(event.id, :update)
    @service.sync_calendar(calendar.reload)
    assert_not Calendars::Event.exists?(event.id)
  end

  test "an event the server has twice doesn't make every sync read the calendar whole" do
    calendar, event = calendar_with_meeting
    twice = calendar_query_response([ { uid: event.uid, summary: "One" }, { uid: event.uid, summary: "Two" } ])
    stub_request(:report, calendar.remote_url).to_return(status: 207, body: twice)

    @service.sync_calendar(calendar)
    assert_equal [ "Two", "ctag-updated" ], [ event.reload.summary, calendar.reload.ctag ]
  end

  test "an event deleted on the server and changed here while the sync reads stays until the server heard of it" do
    calendar, event = calendar_with_meeting
    stub_request(:report, calendar.remote_url).to_return do
      Calendars::Event.find(event.id).update!(summary: "Moved to room B", unsent_since: Time.current)
      { status: 207, body: calendar_query_response([]) }
    end

    @service.sync_calendar(calendar)
    assert_equal "Moved to room B", event.reload.summary
    assert_nil calendar.reload.ctag
  end

  test "a change made while the server turns down the one before it isn't taken back with it" do
    _, event = calendar_with_meeting
    work = calendars_calendars(:work)
    event.update!(calendar: work, unsent_since: 1.minute.ago)
    stub_request(:put, "#{work.remote_url}#{event.uid}.ics").to_return do
      Calendars::Event.find(event.id).update!(summary: "Shorter", unsent_since: Time.current)
      { status: 409 }
    end

    PushEventJob.perform_now(event.id, :move)
    assert_equal [ work, "Shorter" ], [ event.reload.calendar, event.summary ]
    assert event.unsent?
  end

  test "a move that waited for long leaves an event alone that was changed on the server since" do
    calendar, event = calendar_with_meeting
    event.update!(calendar: calendars_calendars(:work), unsent_since: 3.hours.ago)
    stub_request(:head, event.remote_href).to_return(status: 200, headers: { "ETag" => '"changed-on-the-phone"' })

    PushEventJob.perform_now(event.id, :move)
    assert_equal [ calendar, nil ], [ event.reload.calendar, event.unsent_since ]
    assert_not_requested :delete, event.remote_href
  end

  test "an event changed again before its move got to the server is still moved there" do
    _, event = calendar_with_meeting
    work = calendars_calendars(:work)
    old_address = event.remote_href
    event.update!(calendar: work, summary: "Moved and renamed", unsent_since: Time.current)
    made = stub_request(:put, "#{work.remote_url}#{event.uid}.ics").with(body: /Moved and renamed/).to_return(status: 201)
    gone = stub_request(:delete, old_address).to_return(status: 204)

    PushEventJob.perform_now(event.id, :update)
    assert_requested made
    assert_requested gone
    assert_equal "#{work.remote_url}#{event.uid}.ics", event.reload.remote_href
  end

  test "a change that waited for the server or a password goes with the first sync that gets through" do
    calendar, event = calendar_with_meeting
    event.update!(summary: "Moved to room B", unsent_since: Time.current)
    refused = stub_request(:put, event.remote_href).to_return(status: 401)
    PushEventJob.perform_now(event.id, :update)
    assert event.reload.unsent?
    remove_request_stub(refused)

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Team Meeting" } ]))
    travel 1.hour do
      assert_enqueued_with(job: PushEventJob, args: [ event.id, :update ]) { @service.sync_calendar(calendar.reload) }
      assert_equal "Moved to room B", event.reload.summary
    end
  end

  test "a change that waited for long doesn't go over one made on the server since" do
    calendar, event = calendar_with_meeting
    event.update!(summary: "This morning", unsent_since: 3.hours.ago)
    put = stub_request(:put, event.remote_href).to_return(status: 412)
    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: event.uid, summary: "On the phone, later" } ]))

    PushEventJob.perform_now(event.id, :update)
    @service.sync_calendar(calendar.reload)
    assert_requested put, times: 1
    assert_equal "On the phone, later", event.reload.summary
  end

  test "an event the server didn't let go of is read again" do
    calendar, event = calendar_with_meeting
    calendar.update!(ctag: "same")
    stub_request(:delete, event.remote_href).to_return(status: 403)

    DeleteCalendarEventJob.perform_now({ remote_href: event.remote_href, etag: event.etag, calendar_id: calendar.id, uid: event.uid })
    assert_nil calendar.reload.ctag
  end

  test "a change that never got to the server is let go of after a day" do
    calendar, event = calendar_with_meeting
    calendar.update!(sync_token: "token", ctag: "ctag-updated")
    event.update_columns(summary: "Never sent", unsent_since: 25.hours.ago)
    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Team Meeting" } ]))

    @service.sync_calendar(calendar)
    assert_equal "Team Meeting", event.reload.summary
  end

  test "a new calendar's events are all read, though the server says nothing changed since it was found" do
    @account.calendars.destroy_all
    stub_discovery(calendars_list_response.sub("ctag-personal-123", "ctag-updated"))
    @service.discover_calendars
    calendar = @account.calendars.reload.sole
    stub_request(:propfind, calendar.remote_url).to_return(status: 207, body: sync_token_response)
    stub_request(:report, calendar.remote_url).with(body: /calendar-query/).to_return(status: 207, body: calendar_query_response([ { uid: "birthday" } ]))
    stub_request(:report, calendar.remote_url).with(body: /sync-collection/).to_return(status: 207, body: calendar_query_response([]))

    @service.sync_calendar(calendar)
    assert_equal [ "birthday" ], calendar.events.pluck(:uid)
    assert_equal "ctag-updated", calendar.reload.ctag
  end

  test "a change on the server while the sync reads the calendar is found by the next one" do
    calendar, event = calendar_with_meeting
    ctag, summary, etag = "one", "Team Meeting", "etag-#{event.uid}"
    stub_request(:propfind, calendar.remote_url).to_return { { status: 207, body: sync_token_response.sub("ctag-updated", ctag) } }
    stub_request(:report, calendar.remote_url).with(body: /calendar-query/).to_return do
      answer = calendar_query_response([ { uid: event.uid, summary: summary } ]).sub("etag-#{event.uid}", etag)
      ctag, summary, etag = "two", "Moved on a phone", "etag-new"
      { status: 207, body: answer }
    end
    stub_request(:report, calendar.remote_url).with(body: /sync-collection/).to_return(status: 207, body: calendar_query_response([]))

    @service.sync_calendar(calendar)
    @account.mark_synced!
    @service.sync_calendar(calendar)

    assert_equal "Moved on a phone", event.reload.summary
  end

  test "an event changed here and on the server since the last sync becomes the server's" do
    calendar, event = calendar_with_meeting
    event.update!(summary: "Changed here", etag: "from-before")
    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: event.uid, summary: "Changed there" } ]))

    @service.sync_calendar(calendar)
    assert_equal "Changed there", event.reload.summary
  end

  test "full_sync removes events deleted from server" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil)

    # An event the server had, and no longer lists
    orphan = calendar.events.create!(
      uid: "orphan-event",
      summary: "Orphan",
      starts_at: 1.hour.from_now,
      ends_at: 2.hours.from_now,
      etag: "etag-orphan",
      remote_href: "#{calendar.remote_url}orphan-event.ics"
    )

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: calendar_query_response([
        { uid: "server-event", summary: "Server Event" }
      ]))

    stub_request(:propfind, calendar.remote_url)
      .to_return(status: 207, body: sync_token_response)

    @service.sync_calendar(calendar)

    assert_not Calendars::Event.exists?(id: orphan.id)
    assert calendar.events.exists?(uid: "server-event")
  end

  test "an event on the server that can't be read stays as it was here, and isn't pushed without its exceptions" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil)
    kept = calendar.events.create!(uid: "large", summary: "Large", starts_at: 1.hour.from_now, ends_at: 2.hours.from_now,
      is_recurring: true, rrule: "FREQ=DAILY", etag: "etag-large", remote_href: @service.send(:resolve_url, "/calendars/large.ics"), raw_icalendar: "BEGIN:VCALENDAR")
    most = IcalendarFile::MAX_BYTES
    silence_warnings { IcalendarFile.const_set(:MAX_BYTES, 10) }
    stub_request(:report, calendar.remote_url).to_return(status: 207, body: calendar_query_response([ { uid: "large" } ]))
    stub_request(:propfind, calendar.remote_url).to_return(status: 207, body: sync_token_response)

    @service.sync_calendar(calendar)

    assert_equal "Large", kept.reload.summary
    assert_raises(IcalendarFile::Unreadable) { Caldav::EventIcalendar.new(kept).to_ical }
  ensure
    silence_warnings { IcalendarFile.const_set(:MAX_BYTES, most) }
  end

  test "an event that can't be read also stays after its address was let go of" do
    calendar = calendars_calendars(:personal)
    address, kept = calendar.remote_url, calendars_events(:meeting).id
    @account.update!(username: "someone", password: "typed-again")
    calendar.reload.update!(remote_url: address)
    most = IcalendarFile::MAX_BYTES
    silence_warnings { IcalendarFile.const_set(:MAX_BYTES, 10) }
    stub_request(:report, address).to_return(status: 207, body: calendar_query_response([ { uid: "meeting-123@dobase" } ]))
    stub_request(:propfind, address).to_return(status: 207, body: sync_token_response)

    CaldavSyncService.new(@account.reload).sync_calendar(calendar)

    assert Calendars::Event.exists?(kept)
  ensure
    silence_warnings { IcalendarFile.const_set(:MAX_BYTES, most) }
  end

  test "full_sync keeps events that never reached the server" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil)
    calendar.events.destroy_all
    # Made here while the server was listing its events, or refused by it when it was pushed
    unsent = calendar.events.create!(uid: "unsent@dobase", summary: "Not on the server yet", starts_at: 1.hour.from_now, ends_at: 2.hours.from_now)

    stub_request(:report, calendar.remote_url).to_return(status: 207, body: calendar_query_response([ { uid: "server-event", summary: "Server Event" } ]))
    stub_request(:propfind, calendar.remote_url).to_return(status: 207, body: sync_token_response)

    @service.sync_calendar(calendar)

    assert_equal [ "server-event", "unsent@dobase" ], calendar.events.order(:uid).pluck(:uid)
    assert_nil unsent.reload.remote_href
  end

  test "an untitled or invalid event doesn't hold up the sync" do
    personal = calendars_calendars(:personal)
    work = calendars_calendars(:work)
    [ personal, work ].each { |calendar| calendar.update!(sync_token: nil, ctag: nil) }
    personal.events.destroy_all

    stub_request(:report, personal.remote_url).to_return(status: 207, body: calendar_query_response([
      { uid: "untitled", ics: <<~ICS },
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:untitled
        DTSTART:20301008T140000Z
        DTEND:20301008T150000Z
        END:VEVENT
        END:VCALENDAR
      ICS
      { uid: "backwards", summary: "Ends before it starts", starts_at: 2.hours.from_now, ends_at: 1.hour.from_now },
      { uid: "fine", summary: "Fine" }
    ]))
    stub_request(:report, work.remote_url)
      .to_return(status: 207, body: calendar_query_response([ { uid: "planning", summary: "Planning" } ]))
    stub_request(:propfind, /caldav\.icloud\.com/).to_return(status: 207, body: sync_token_response)

    @service.sync_all_calendars

    assert_equal "(No title)", personal.events.find_by!(uid: "untitled").summary
    assert_equal [ "fine", "untitled" ], personal.events.order(:uid).pluck(:uid)
    assert work.events.exists?(uid: "planning")
    assert_equal "https://caldav.icloud.com/sync/token-updated", personal.reload.sync_token
  end

  test "delta_sync handles deleted events" do
    calendar = calendars_calendars(:personal)
    event = calendar.events.create!(
      uid: "deleted-event",
      summary: "To Be Deleted",
      starts_at: 1.hour.from_now,
      ends_at: 2.hours.from_now
    )

    stub_request(:propfind, calendar.remote_url)
      .to_return(status: 207, body: ctag_response(calendar.ctag))

    stub_request(:report, calendar.remote_url)
      .to_return(status: 207, body: delta_sync_response(calendar.sync_token, [ "deleted-event" ], []))

    @service.sync_calendar(calendar)

    assert_not Calendars::Event.exists?(id: event.id)
  end

  test "delta_sync falls back to full sync on invalid token" do
    calendar = calendars_calendars(:personal)
    old_token = calendar.sync_token

    # First: ctag check
    stub_request(:propfind, calendar.remote_url)
      .to_return(
        { status: 207, body: ctag_response(calendar.ctag) },
        { status: 207, body: sync_token_response }
      )

    # Delta sync returns 403 (invalid token)
    stub_request(:report, calendar.remote_url)
      .to_return(
        { status: 403, body: "" },
        { status: 207, body: calendar_query_response([]) }
      )

    @service.sync_calendar(calendar)

    calendar.reload
    # After fallback to full sync, token should be updated (not the old one)
    assert_not_equal old_token, calendar.sync_token
  end

  test "a request the server answers with 401 is an authentication error" do
    calendar = calendars_calendars(:personal)
    stub_request(:any, /caldav\.icloud\.com/).to_return(status: 401)

    assert_raises(CaldavSyncService::AuthenticationError) { @service.sync_all_calendars }
    assert_raises(CaldavSyncService::AuthenticationError) { @service.discover_calendars }
    assert_raises(CaldavSyncService::AuthenticationError) { @service.update_event(calendars_events(:meeting)) }
    assert_equal "abc123", calendar.reload.ctag
  end

  # Event push tests

  test "a calendar server on a local address isn't contacted" do
    @account.update!(caldav_url: "http://169.254.169.254/latest/", password: "typed-again")

    error = assert_raises(CaldavSyncService::ConnectionError) { @service.discover_calendars }
    assert_match "local address", error.message
  end

  test "an event isn't pushed to a local address the server pointed at" do
    calendar = calendars_calendars(:personal)
    calendar.update!(remote_url: "http://127.0.0.1/calendars/personal/")
    event = calendar.events.create!(uid: "pushed@dobase", summary: "Pushed", starts_at: 1.hour.from_now, ends_at: 2.hours.from_now)

    assert_raises(CaldavSyncService::ConnectionError) { @service.create_event(event) }
  end

  test "create_event pushes event to server" do
    calendar = calendars_calendars(:personal)
    event = calendar.events.create!(
      uid: "new-local-event@dobase",
      summary: "New Event",
      starts_at: 1.hour.from_now,
      ends_at: 2.hours.from_now
    )

    expected_url = "#{calendar.remote_url}#{event.uid}.ics"
    stub_request(:put, expected_url)
      .to_return(status: 201, headers: { "ETag" => '"new-etag-123"' })

    @service.create_event(event)

    event.reload
    assert_equal "new-etag-123", event.etag
    assert_equal expected_url, event.remote_href
  end

  test "create_event and update_event PUT calendar objects without a METHOD" do
    event = calendars_events(:meeting)
    bodies = []
    stub_request(:put, /.*/).to_return do |request|
      bodies << request.body
      { status: 201, headers: { "ETag" => '"etag"' } }
    end

    @service.create_event(event)
    @service.update_event(event.reload)

    assert_equal 2, bodies.size
    bodies.each do |body|
      assert_includes body, "BEGIN:VCALENDAR"
      assert_no_match(/^METHOD:/, body)
    end
  end

  test "update_event pushes changes to server" do
    event = calendars_events(:meeting)
    event.update!(summary: "Updated Meeting")

    stub_request(:put, event.remote_href)
      .to_return(status: 200, headers: { "ETag" => '"updated-etag"' })

    @service.update_event(event)

    event.reload
    assert_equal "updated-etag", event.etag
  end

  test "update_event sends If-Match header with etag" do
    event = calendars_events(:meeting)
    original_etag = event.etag

    stub = stub_request(:put, event.remote_href)
      .with(headers: { "If-Match" => %("#{original_etag}") })
      .to_return(status: 200, headers: { "ETag" => '"new-etag"' })

    @service.update_event(event)

    assert_requested stub
  end

  test "update_event sends its change again when the event changed on the server since the last sync" do
    event = calendars_events(:meeting)
    event.update!(summary: "Team Meeting, moved to room B")
    stale = stub_request(:put, event.remote_href).with(headers: { "If-Match" => '"etag-meeting-123"' }).to_return(status: 412)
    stub_request(:head, event.remote_href).to_return(status: 200, headers: { "ETag" => 'W/"changed-on-server"' })
    current = stub_request(:put, event.remote_href)
      .with(headers: { "If-Match" => 'W/"changed-on-server"' }, body: /moved to room B/)
      .to_return(status: 204, headers: { "ETag" => '"after-update"' })

    @service.update_event(event)

    assert_requested stale
    assert_requested current
    assert_equal "after-update", event.reload.etag
  end

  test "update_event doesn't bring back an event that was deleted on the server" do
    event = calendars_events(:meeting)
    put = stub_request(:put, event.remote_href).to_return(status: 412)
    stub_request(:head, event.remote_href).to_return(status: 404)

    error = assert_raises(CaldavSyncService::SyncError) { @service.update_event(event) }
    assert_match "404", error.message
    assert_requested put, times: 1
  end

  test "delete_event is done when the event turns out to be gone from the server" do
    event = calendars_events(:meeting)
    stub_request(:delete, event.remote_href).to_return(status: 412)
    stub_request(:head, event.remote_href).to_return(status: 404)

    assert_nothing_raised { @service.delete_event(event) }
  end

  test "delete_event gives up when the server turns the second try down too" do
    event = calendars_events(:meeting)
    deletion = stub_request(:delete, event.remote_href).to_return(status: 412)
    stub_request(:head, event.remote_href).to_return(status: 200, headers: { "ETag" => '"changed-again"' })

    error = assert_raises(CaldavSyncService::SyncError) { @service.delete_event(event) }
    assert_match "412", error.message
    assert_requested deletion, times: 2
  end

  test "update_event sends the organizer and attendees" do
    event = calendars_events(:meeting)
    event.update!(organizer_email: "rachel@example.com", organizer_name: "Rachel Kim", attendees: [
      { "email" => "rachel@example.com", "name" => "Rachel Kim", "status" => "accepted" },
      { "email" => "sophie@example.com", "name" => nil, "status" => nil }
    ])
    sent = nil
    stub_request(:put, event.remote_href).to_return do |request|
      sent = request.body
      { status: 204, headers: { "ETag" => '"with-attendees"' } }
    end

    @service.update_event(event)

    vevent = Icalendar::Calendar.parse(sent).sole.events.sole
    assert_equal [ "mailto:rachel@example.com", [ "Rachel Kim" ] ], [ vevent.organizer.to_s, vevent.organizer.ical_params["cn"] ]
    attendees = vevent.attendee.map { |attendee| [ attendee.to_s, attendee.ical_params["cn"], attendee.ical_params["partstat"] ] }
    assert_equal [
      [ "mailto:rachel@example.com", [ "Rachel Kim" ], [ "ACCEPTED" ] ],
      [ "mailto:sophie@example.com", nil, [ "NEEDS-ACTION" ] ]
    ], attendees
    assert_equal "with-attendees", event.reload.etag
  end

  test "update_event keeps the skipped and changed occurrences of a synced repeating event" do
    event = synced_standup
    event.update!(summary: "Daily standup")

    ics = capture_put(event.remote_href) { @service.update_event(event) }

    calendar = Icalendar::Calendar.parse(ics).sole
    series, moved = calendar.events
    assert_equal [ "Daily standup", nil, "FREQ=DAILY;COUNT=5" ], [ series.summary, series.recurrence_id, series.rrule.first.value_ical ]
    assert_equal [ Time.utc(2030, 1, 9, 8, 30) ], series.exdate.flatten.map { |time| time.to_time.utc }
    assert_equal [ "Standup (moved)", Time.utc(2030, 1, 10, 8, 30) ], [ moved.summary, moved.recurrence_id.to_time.utc ]
    assert_equal [ "Europe/Amsterdam" ], calendar.timezones.map { |timezone| timezone.tzid.to_s }
  end

  test "update_event leaves out the old exceptions once the series starts at another time" do
    event = synced_standup
    event.update!(starts_at: event.starts_at + 1.hour, ends_at: event.ends_at + 1.hour)

    ics = capture_put(event.remote_href) { @service.update_event(event) }

    series, *others = Icalendar::Calendar.parse(ics).sole.events
    assert_empty series.exdate
    assert_empty others
  end

  test "EventIcalendar writes EXDATE and RECURRENCE-ID overrides for local recurring events" do
    event = Time.use_zone("Amsterdam") do
      calendars_calendars(:personal).events.create!(
        uid: "local-standup@dobase",
        summary: "Standup",
        starts_at: Time.zone.local(2030, 1, 7, 9, 30),
        ends_at: Time.zone.local(2030, 1, 7, 9, 45),
        recurrence_frequency: "weekly",
        recurrence_days_of_week: [ "MO" ],
        recurrence_end_type: "count",
        recurrence_count: 4
      )
    end

    Time.use_zone("Amsterdam") do
      event.exclude_occurrence(event.parse_occurrence_time("2030-01-14T09:30:00+01:00"))
      event.update_occurrence(event.parse_occurrence_time("2030-01-21T09:30:00+01:00"), {
        summary: "Standup (late)",
        start_time: "2030-01-21T11:00",
        end_time: "2030-01-21T11:30",
        location: "Cafe"
      })
    end

    ics = Caldav::EventIcalendar.new(event.reload).to_ical
    calendar = Icalendar::Calendar.parse(ics).sole
    series, moved = calendar.events
    assert_equal [ Time.utc(2030, 1, 14, 8, 30) ], series.exdate.flatten.map { |time| time.to_time.utc }
    assert_equal [ "Standup (late)", "Cafe", Time.utc(2030, 1, 21, 8, 30) ],
      [ moved.summary, moved.location, moved.recurrence_id.to_time.utc ]

    parsed = IcsParserService.new(ics, time_zone: "Amsterdam").parse
    schedule = IceCube::Schedule.from_yaml(parsed[:recurrence_schedule])
    assert_equal [ Time.utc(2030, 1, 7, 8, 30), Time.utc(2030, 1, 28, 8, 30) ], schedule.all_occurrences.map(&:utc)
    assert_equal [ "Standup (late)" ], parsed[:recurrence_overrides].map { |o| o["summary"] }
  end

  test "EventIcalendar writes DATE EXDATE and RECURRENCE-ID for all-day recurring events" do
    event = calendars_calendars(:personal).events.create!(
      uid: "rent@dobase",
      summary: "Rent",
      all_day: true,
      start_time: "2030-01-10",
      end_time: "2030-01-10",
      recurrence_frequency: "monthly",
      recurrence_end_type: "count",
      recurrence_count: 4
    )
    event.exclude_occurrence(event.parse_occurrence_time("2030-02-10"))
    event.update_occurrence(event.parse_occurrence_time("2030-03-10"), {
      summary: "Rent (Monday)",
      all_day: true,
      start_time: "2030-03-11",
      end_time: "2030-03-11"
    })

    ics = Caldav::EventIcalendar.new(event.reload).to_ical
    assert_includes ics, "EXDATE;VALUE=DATE:20300210"
    assert_includes ics, "RECURRENCE-ID;VALUE=DATE:20300310"
    parsed = IcsParserService.new(ics).parse
    schedule = IceCube::Schedule.from_yaml(parsed[:recurrence_schedule])
    assert_equal [ Time.utc(2030, 1, 10), Time.utc(2030, 4, 10) ], schedule.all_occurrences
  end

  test "excluding a previously moved occurrence drops its RECURRENCE-ID VEVENT and writes EXDATE" do
    event = synced_standup
    occ_time = event.parse_occurrence_time("2030-01-10T09:30:00+01:00")
    assert event.exclude_occurrence(occ_time)

    ics = capture_put(event.remote_href) { @service.update_event(event.reload) }
    series, *others = Icalendar::Calendar.parse(ics).sole.events
    assert_empty others
    assert_equal [ Time.utc(2030, 1, 9, 8, 30), Time.utc(2030, 1, 10, 8, 30) ],
      series.exdate.flatten.map { |time| time.to_time.utc }.sort
  end

  test "EventIcalendar copies organizer and attendees from the series to new override VEVENTs" do
    event = Time.use_zone("Amsterdam") do
      calendars_calendars(:personal).events.create!(
        uid: "invited-standup@dobase",
        summary: "Standup",
        starts_at: Time.zone.local(2030, 1, 7, 9, 30),
        ends_at: Time.zone.local(2030, 1, 7, 9, 45),
        recurrence_frequency: "weekly",
        recurrence_days_of_week: [ "MO" ],
        recurrence_end_type: "count",
        recurrence_count: 4,
        organizer_email: "rachel@example.com",
        organizer_name: "Rachel Kim",
        attendees: [
          { "email" => "rachel@example.com", "name" => "Rachel Kim", "status" => "accepted" },
          { "email" => "sam@example.com", "name" => "Sam Lee", "status" => "tentative" }
        ]
      )
    end

    Time.use_zone("Amsterdam") do
      event.update_occurrence(event.parse_occurrence_time("2030-01-14T09:30:00+01:00"), {
        summary: "Standup (moved)",
        start_time: "2030-01-15T11:00",
        end_time: "2030-01-15T11:30"
      })
    end

    ics = Caldav::EventIcalendar.new(event.reload).to_ical
    _series, override = Icalendar::Calendar.parse(ics).sole.events
    assert_equal "mailto:rachel@example.com", override.organizer.to_s
    assert_equal [ "Rachel Kim" ], override.organizer.ical_params["cn"]
    assert_equal [
      [ "mailto:rachel@example.com", [ "Rachel Kim" ], [ "ACCEPTED" ] ],
      [ "mailto:sam@example.com", [ "Sam Lee" ], [ "TENTATIVE" ] ]
    ], override.attendee.map { |a| [ a.to_s, a.ical_params["cn"], a.ical_params["partstat"] ] }
  end

  test "save_event keeps overrides sent by the server even when starts_at or rrule changes" do
    calendar = calendars_calendars(:personal)
    initial_ics = <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      BEGIN:VEVENT
      UID:sync-keep-overrides@icloud
      DTSTART;TZID=Europe/Amsterdam:20300107T093000
      DTEND;TZID=Europe/Amsterdam:20300107T094500
      RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=5
      SUMMARY:Standup
      END:VEVENT
      BEGIN:VEVENT
      UID:sync-keep-overrides@icloud
      RECURRENCE-ID;TZID=Europe/Amsterdam:20300114T093000
      DTSTART;TZID=Europe/Amsterdam:20300114T110000
      DTEND;TZID=Europe/Amsterdam:20300114T111500
      SUMMARY:Standup (moved)
      END:VEVENT
      END:VCALENDAR
    ICS
    @service.send(:save_event, calendar, @service.send(:parse_event, initial_ics).merge(etag: "1", remote_url: "#{calendar.remote_url}sync-keep.ics"))

    updated_ics = initial_ics.sub("RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=5", "RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=8")
    @service.send(:save_event, calendar, @service.send(:parse_event, updated_ics).merge(etag: "2", remote_url: "#{calendar.remote_url}sync-keep.ics"))

    event = calendar.events.find_by!(uid: "sync-keep-overrides@icloud")
    assert_equal "FREQ=WEEKLY;COUNT=8;BYDAY=MO", event.rrule
    assert_equal [ "Standup (moved)" ], event.active_recurrence_overrides.map { |o| o["summary"] }
  end

  test "saving all events on a synced series with a server-spelled rule keeps exceptions on PUT" do
    calendar = calendars_calendars(:personal)
    ics_from_server = <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      BEGIN:VEVENT
      UID:server-rule-put@icloud
      DTSTART;TZID=Europe/Amsterdam:20300107T093000
      DTEND;TZID=Europe/Amsterdam:20300107T094500
      RRULE:BYDAY=MO;WKST=MO;INTERVAL=1;FREQ=WEEKLY;UNTIL=20300630
      EXDATE;TZID=Europe/Amsterdam:20300114T093000
      SUMMARY:Standup
      END:VEVENT
      BEGIN:VEVENT
      UID:server-rule-put@icloud
      RECURRENCE-ID;TZID=Europe/Amsterdam:20300121T093000
      DTSTART;TZID=Europe/Amsterdam:20300121T110000
      DTEND;TZID=Europe/Amsterdam:20300121T111500
      SUMMARY:Standup (moved)
      END:VEVENT
      END:VCALENDAR
    ICS
    @service.send(:save_event, calendar, @service.send(:parse_event, ics_from_server).merge(etag: "1", remote_url: "#{calendar.remote_url}server-rule-put.ics"))
    event = calendar.events.find_by!(uid: "server-rule-put@icloud")

    Time.use_zone("Amsterdam") do
      event.load_recurrence_for_form
      event.update!(
        summary: "Team standup",
        recurrence_frequency: event.recurrence_frequency,
        recurrence_interval: event.recurrence_interval,
        recurrence_days_of_week: event.recurrence_days_of_week,
        recurrence_end_type: event.recurrence_end_type,
        recurrence_until: event.recurrence_until
      )
    end

    put_ics = capture_put(event.remote_href) { @service.update_event(event.reload) }
    series, moved = Icalendar::Calendar.parse(put_ics).sole.events
    assert_equal "Team standup", series.summary
    assert_equal [ Time.utc(2030, 1, 14, 8, 30) ], series.exdate.flatten.map { |t| t.to_time.utc }
    assert_equal [ "Standup (moved)", Time.utc(2030, 1, 21, 8, 30) ], [ moved.summary, moved.recurrence_id.to_time.utc ]
  end

  test "move_event creates the event in its new calendar and deletes it from the old one" do
    event = calendars_events(:meeting)
    old_href, old_etag = event.remote_href, event.etag
    work = calendars_calendars(:work)
    event.update!(calendar: work)

    created = stub_request(:put, "#{work.remote_url}#{event.uid}.ics")
      .with { |request| !request.headers.key?("If-Match") }
      .to_return(status: 201, headers: { "ETag" => '"in-work"' })
    deleted = stub_request(:delete, old_href).with(headers: { "If-Match" => %("#{old_etag}") }).to_return(status: 204)

    @service.move_event(event)

    assert_requested created
    assert_requested deleted
    assert_equal [ "#{work.remote_url}#{event.uid}.ics", "in-work" ], [ event.reload.remote_href, event.etag ]
  end

  test "a move that the old calendar refuses to let go still leaves the event in the new one" do
    event = calendars_events(:meeting)
    old_href = event.remote_href
    work = calendars_calendars(:work)
    event.update!(calendar: work)
    stub_request(:put, "#{work.remote_url}#{event.uid}.ics").to_return(status: 201, headers: { "ETag" => '"in-work"' })
    stub_request(:delete, old_href).to_return(status: 403)

    assert_nothing_raised { @service.move_event(event) }

    assert_equal "#{work.remote_url}#{event.uid}.ics", event.reload.remote_href
  end

  test "delete_event removes event from server" do
    event = calendars_events(:meeting)

    stub = stub_request(:delete, event.remote_href)
      .with(headers: { "If-Match" => %("#{event.etag}") })
      .to_return(status: 204)

    @service.delete_event(event)

    assert_requested stub
  end

  test "delete_event handles 404 gracefully" do
    event = calendars_events(:meeting)

    stub_request(:delete, event.remote_href).to_return(status: 404)

    # Should not raise
    assert_nothing_raised do
      @service.delete_event(event)
    end
  end

  test "delete_event finds an event without an address by its UID, and skips one that has neither" do
    event = calendars_events(:meeting)
    deletion = stub_request(:delete, "#{event.calendar.remote_url}#{event.uid}.ics").to_return(status: 204)
    event.remote_href = nil

    @service.delete_event(event)
    assert_requested deletion

    event.uid = nil
    @service.delete_event(event)
    assert_requested deletion, times: 1
  end

  # ICS generation tests

  test "alerts set in another calendar app are read from their VALARMs, and go back to the server as they came" do
    ics = <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Apple Inc.//iPhone OS 26.1//EN
      BEGIN:VEVENT
      UID:dentist@example.com
      DTSTART:20301201T090000Z
      DTEND:20301201T100000Z
      SUMMARY:Dentist
      BEGIN:VALARM
      UID:A1B2
      X-WR-ALARMUID:A1B2
      TRIGGER:-PT17H
      ACTION:DISPLAY
      DESCRIPTION:Reminder
      ACKNOWLEDGED:20301130T160000Z
      END:VALARM
      BEGIN:VALARM
      TRIGGER;RELATED=END:-PT2H
      ACTION:AUDIO
      END:VALARM
      BEGIN:VALARM
      TRIGGER;VALUE=DATE-TIME:19760401T005545Z
      ACTION:NONE
      END:VALARM
      END:VEVENT
      END:VCALENDAR
    ICS
    calendar = calendars_calendars(:personal)
    service = CaldavSyncService.new(calendar.account)

    service.send(:save_event, calendar, IcsParserService.new(ics).parse.merge(etag: "1", remote_url: "#{calendar.remote_url}dentist.ics"))
    event = calendar.events.find_by!(uid: "dentist@example.com")
    # Two hours before the end of an hour is an hour before the start; ACTION:NONE is no alert
    assert_equal [ 60, 1020 ], event.reminders

    event.update!(reminders: [ "1020", "75m" ])
    sent = Icalendar::Calendar.parse(Caldav::EventIcalendar.new(event).to_ical).sole.events.sole

    kept = sent.alarms.find { |alarm| alarm.custom_property("x_wr_alarmuid").first.to_s == "A1B2" }
    assert_equal "-PT17H", kept.trigger.value_ical
    assert_equal Time.utc(2030, 11, 30, 16), kept.acknowledged.to_time
    assert_equal [ "NONE" ], sent.alarms.select { |alarm| alarm.action.to_s == "NONE" }.map { |alarm| alarm.action.to_s }
    assert_equal "-PT1H15M", sent.alarms.find { |alarm| alarm.action.to_s == "DISPLAY" && alarm != kept }.trigger.value_ical
    assert_equal 3, sent.alarms.size, "the alert an hour before was taken away"
    assert_equal [ 75, 1020 ], IcsParserService.new(Caldav::EventIcalendar.new(event).to_ical).parse[:reminders]
  end

  test "an event synced before alerts were kept reads them from what the server sent, and keeps them when changed here" do
    event = calendars_calendars(:personal).events.create!(uid: "old@example.com", summary: "Old", starts_at: Time.utc(2030, 12, 1, 9),
      ends_at: Time.utc(2030, 12, 1, 10), raw_icalendar: <<~ICS)
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:old@example.com
        DTSTART:20301201T090000Z
        DTEND:20301201T100000Z
        SUMMARY:Old
        BEGIN:VALARM
        TRIGGER:-PT30M
        ACTION:DISPLAY
        DESCRIPTION:Reminder
        END:VALARM
        END:VEVENT
        END:VCALENDAR
      ICS
    event.update_column(:reminders, nil)

    event = Calendars::Event.find(event.id)
    assert_equal [ 30 ], event.reminders
    event.update!(summary: "Old, renamed")

    assert_includes Caldav::EventIcalendar.new(event).to_ical, "TRIGGER:-PT30M"
  end

  test "an all-day event's alerts count from its midnight, and one on the day is after it" do
    event = calendars_calendars(:personal).events.create!(uid: "offsite@dobase", summary: "Offsite", all_day: true,
      starts_at: Time.utc(2030, 12, 2), ends_at: Time.utc(2030, 12, 3), reminders: [ "1d@09:00", "@08:00" ])

    ics = Caldav::EventIcalendar.new(event).to_ical

    assert_includes ics, "TRIGGER:-PT15H"
    assert_includes ics, "TRIGGER:PT8H"
    assert_equal [ -480, 900 ], IcsParserService.new(ics).parse[:reminders]
  end

  test "builds valid icalendar for timed event" do
    event = calendars_events(:meeting)

    ics = Caldav::EventIcalendar.new(event).to_ical

    assert_includes ics, "BEGIN:VCALENDAR"
    assert_includes ics, "BEGIN:VEVENT"
    assert_includes ics, "UID:#{event.uid}"
    assert_includes ics, "SUMMARY:#{event.summary}"
    assert_includes ics, "LOCATION:#{event.location}"
    assert_includes ics, "END:VEVENT"
    assert_includes ics, "END:VCALENDAR"
  end

  test "sends the times of an event in UTC" do
    event = calendars_events(:meeting)

    ics = Caldav::EventIcalendar.new(event).to_ical

    assert_includes ics, "DTSTART:#{event.starts_at.utc.strftime('%Y%m%dT%H%M%SZ')}"
    assert_includes ics, "DTEND:#{event.ends_at.utc.strftime('%Y%m%dT%H%M%SZ')}"
    assert_match(/^DTSTAMP:\d{8}T\d{6}Z\r?$/, ics)
    Time.use_zone("Tokyo") do
      assert_equal event.starts_at, IcsParserService.new(ics).parse[:starts_at]
    end
  end

  test "sends a repeating event at its local time with its time zone, so it stays there when the clocks change" do
    event = Time.use_zone("Amsterdam") do
      calendars_calendars(:personal).events.create!(uid: "weekly@dobase", summary: "Weekly",
        starts_at: Time.zone.local(2026, 10, 5, 10), ends_at: Time.zone.local(2026, 10, 5, 11),
        recurrence_frequency: "weekly", recurrence_end_type: "count", recurrence_count: 5)
    end

    ics = Time.use_zone("UTC") { Caldav::EventIcalendar.new(event.reload).to_ical }

    assert_includes ics, "DTSTART;TZID=Europe/Amsterdam:20261005T100000"
    assert_includes ics, "DTEND;TZID=Europe/Amsterdam:20261005T110000"
    # The zone is described for clients that don't know its name
    timezone = Icalendar::Calendar.parse(ics).sole.timezones.sole
    assert_equal "Europe/Amsterdam", timezone.tzid.to_s
    assert_equal [ "+02:00", "+01:00" ], [ DateTime.new(2026, 10, 5, 10), DateTime.new(2026, 10, 26, 10) ].map { |time| timezone.offset_for_local(time).to_s }

    # Read back by someone in another time zone: 10:00 in Amsterdam before and after October 25th
    read_back = IcsParserService.new(ics, time_zone: "America/New_York").parse
    assert_equal [ event.starts_at, event.ends_at ], [ read_back[:starts_at], read_back[:ends_at] ]
    assert_equal [ Time.utc(2026, 10, 5, 8), Time.utc(2026, 10, 12, 8), Time.utc(2026, 10, 19, 8), Time.utc(2026, 10, 26, 9), Time.utc(2026, 11, 2, 9) ],
      IceCube::Schedule.from_yaml(read_back[:recurrence_schedule]).all_occurrences.map(&:utc)
  end

  test "a repeating event synced in another time zone is sent back in that zone" do
    event = synced_standup
    event.update!(summary: "Daily standup")

    ics = Time.use_zone("America/New_York") { Caldav::EventIcalendar.new(event).to_ical }

    assert_includes ics, "DTSTART;TZID=Europe/Amsterdam:20300107T093000"
    assert_equal [ "Europe/Amsterdam" ], Icalendar::Calendar.parse(ics).sole.timezones.map { |timezone| timezone.tzid.to_s }
  end

  test "a repeating event that was synced in UTC stays in UTC" do
    ics = <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      BEGIN:VEVENT
      UID:utc-series@example.com
      DTSTART:20261005T080000Z
      DTEND:20261005T090000Z
      RRULE:FREQ=WEEKLY
      SUMMARY:In UTC
      END:VEVENT
      END:VCALENDAR
    ICS
    event = calendars_calendars(:personal).events.create!(IcsParserService.new(ics, time_zone: "Amsterdam").parse.except(:method).merge(is_recurring: true))

    sent = Caldav::EventIcalendar.new(event).to_ical

    assert_includes sent, "DTSTART:20261005T080000Z"
    assert_no_match(/VTIMEZONE/, sent)
  end

  test "builds valid icalendar for all-day event" do
    event = calendars_events(:all_day_event)

    ics = Caldav::EventIcalendar.new(event).to_ical

    # All-day events should use DATE format, not DATE-TIME
    assert_match(/DTSTART;VALUE=DATE:\d{8}/, ics)
  end

  test "an all-day event made east of UTC is sent with its own dates" do
    event = Time.use_zone("Amsterdam") do
      calendars_calendars(:personal).events.create!(uid: "offsite@dobase", summary: "Offsite", all_day: true,
        start_time: "2030-01-10 00:00", end_time: "2030-01-11 23:59:59")
    end

    ics = Caldav::EventIcalendar.new(event.reload).to_ical

    assert_includes ics, "DTSTART;VALUE=DATE:20300110"
    assert_includes ics, "DTEND;VALUE=DATE:20300112"
  end

  # Response XML generators


  # Events (what a listener outside the browser hears)

  test "a calendar's first sync brings what it has, which is no news" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil, synced_at: nil)
    stub_request(:report, calendar.remote_url).to_return(status: 207, body: calendar_query_response([ { uid: "old-1" }, { uid: "old-2" } ]))
    stub_request(:propfind, calendar.remote_url).to_return(status: 207, body: sync_token_response)

    assert_no_difference -> { Event.count } do
      @service.sync_calendar(calendar)
    end
    assert calendar.events.exists?(uid: "old-2")
    assert_not_nil calendar.reload.synced_at
  end

  test "a sync says what was made, changed and removed on the server, and nothing when nothing was" do
    calendar = calendars_calendars(:personal)
    calendar.update!(sync_token: nil, ctag: nil, synced_at: 1.day.ago)
    calendar.events.destroy_all
    starts = Time.utc(2030, 1, 10, 9)
    lunch = { uid: "lunch", summary: "Lunch", starts_at: starts, ends_at: starts + 1.hour }
    stub_request(:propfind, calendar.remote_url).to_return(status: 207, body: sync_token_response)

    report = stub_request(:report, calendar.remote_url).to_return(status: 207, body: calendar_query_response([ lunch, { uid: "gone", summary: "Gone", starts_at: starts, ends_at: starts } ]))
    made = events_of { @service.sync_calendar(calendar) }
    assert_equal [ [ "calendar.event_created", "Lunch", nil ], [ "calendar.event_created", "Gone", nil ] ], made.map { |event| [ event.kind, event.data["title"], event.user_id ] }

    assert_empty events_of { @service.sync_calendar(calendar) }

    # Changed on the server: a new ctag, and the calendar is read whole
    remove_request_stub(report)
    stub_request(:report, calendar.remote_url).to_return(status: 207, body: calendar_query_response([ lunch.merge(summary: "Long lunch", ends_at: starts + 2.hours) ]))
    calendar.update!(ctag: "before-the-change")
    changed = events_of { @service.sync_calendar(calendar) }
    assert_equal [ [ "calendar.event_updated", "Long lunch", %w[title ends_at] ], [ "calendar.event_deleted", "Gone", nil ] ],
      changed.map { |event| [ event.kind, event.data["title"], event.data["changed"] ] }
  end

  private

  # The meeting as the last sync left it, in a calendar that is read whole
  def calendar_with_meeting
    calendar, event = calendars_calendars(:personal), calendars_events(:meeting)
    calendar.update!(sync_token: nil, ctag: nil)
    event.update_columns(etag: "etag-#{event.uid}", updated_at: 1.day.ago)
    stub_request(:propfind, calendar.remote_url).to_return(status: 207, body: sync_token_response)
    [ calendar, event ]
  end

  def stub_discovery(calendars, at: "https://caldav.icloud.com")
    stub_request(:propfind, "#{at}/").to_return(status: 207, body: principal_response)
    stub_request(:propfind, "#{at}/123456789/principal/").to_return(status: 207, body: calendar_home_response)
    stub_request(:propfind, "#{at}/123456789/calendars/").to_return(status: 207, body: calendars)
  end

  def events_of
    before = Event.maximum(:id).to_i
    yield
    Event.where(id: (before + 1)..).order(:id).to_a
  end

  def capture_put(url)
    sent = nil
    stub_request(:put, url).to_return do |request|
      sent = request.body
      { status: 204, headers: { "ETag" => '"updated"' } }
    end
    yield
    sent
  end

  # A daily standup that skips its third day and was moved to 11:00 on the fourth
  def synced_standup
    ics = <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Example//Server//EN
      BEGIN:VTIMEZONE
      TZID:Europe/Amsterdam
      BEGIN:STANDARD
      DTSTART:19701025T030000
      RRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU
      TZOFFSETFROM:+0200
      TZOFFSETTO:+0100
      END:STANDARD
      BEGIN:DAYLIGHT
      DTSTART:19700329T020000
      RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU
      TZOFFSETFROM:+0100
      TZOFFSETTO:+0200
      END:DAYLIGHT
      END:VTIMEZONE
      BEGIN:VEVENT
      UID:standup@example.com
      DTSTART;TZID=Europe/Amsterdam:20300107T093000
      DTEND;TZID=Europe/Amsterdam:20300107T094500
      RRULE:FREQ=DAILY;COUNT=5
      EXDATE;TZID=Europe/Amsterdam:20300109T093000
      SUMMARY:Standup
      END:VEVENT
      BEGIN:VEVENT
      UID:standup@example.com
      RECURRENCE-ID;TZID=Europe/Amsterdam:20300110T093000
      DTSTART;TZID=Europe/Amsterdam:20300110T110000
      DTEND;TZID=Europe/Amsterdam:20300110T111500
      SUMMARY:Standup (moved)
      END:VEVENT
      END:VCALENDAR
    ICS
    calendar = calendars_calendars(:personal)
    calendar.events.create!(IcsParserService.new(ics).parse.except(:method).merge(
      is_recurring: true, etag: "standup-etag", remote_href: "#{calendar.remote_url}standup.ics"
    ))
  end

  def principal_response
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:">
        <d:response>
          <d:href>/</d:href>
          <d:propstat>
            <d:prop>
              <d:current-user-principal>
                <d:href>/123456789/principal/</d:href>
              </d:current-user-principal>
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
        </d:response>
      </d:multistatus>
    XML
  end

  def calendar_home_response
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        <d:response>
          <d:href>/123456789/principal/</d:href>
          <d:propstat>
            <d:prop>
              <c:calendar-home-set>
                <d:href>/123456789/calendars/</d:href>
              </c:calendar-home-set>
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
        </d:response>
      </d:multistatus>
    XML
  end

  # privileges: what the server lets this user do with the calendar, or nil for a server that doesn't say
  def privileges_xml(privileges)
    return "" unless privileges

    "<d:current-user-privilege-set>#{privileges.map { |privilege| "<d:privilege><d:#{privilege}/></d:privilege>" }.join}</d:current-user-privilege-set>"
  end

  def calendars_list_response(remote_id: nil, privileges: nil)
    remote_id ||= "/123456789/calendars/new-personal/"

    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:x="http://apple.com/ns/ical/">
        <d:response>
          <d:href>/123456789/calendars/</d:href>
          <d:propstat>
            <d:prop>
              <d:resourcetype>
                <d:collection/>
              </d:resourcetype>
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
        </d:response>
        <d:response>
          <d:href>#{remote_id}</d:href>
          <d:propstat>
            <d:prop>
              <d:resourcetype>
                <d:collection/>
                <c:calendar/>
              </d:resourcetype>
              <d:displayname>Personal</d:displayname>
              <x:calendar-color>#3b82f6FF</x:calendar-color>
              <cs:getctag>ctag-personal-123</cs:getctag>
              <d:sync-token>https://caldav.icloud.com/sync/token-new</d:sync-token>
              #{privileges_xml(privileges)}
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
        </d:response>
      </d:multistatus>
    XML
  end

  def calendar_query_response(events)
    events_xml = events.map do |event|
      uid = event[:uid]
      summary = event[:summary] || "Event"
      starts_at = (event[:starts_at] || 1.hour.from_now).strftime("%Y%m%dT%H%M%SZ")
      ends_at = (event[:ends_at] || 2.hours.from_now).strftime("%Y%m%dT%H%M%SZ")

      ics = event[:ics] || <<~ICS
        BEGIN:VCALENDAR
        VERSION:2.0
        PRODID:-//Test//Test//EN
        BEGIN:VEVENT
        UID:#{uid}
        DTSTART:#{starts_at}
        DTEND:#{ends_at}
        SUMMARY:#{summary}
        END:VEVENT
        END:VCALENDAR
      ICS

      <<~XML
        <d:response>
          <d:href>/calendars/#{uid}.ics</d:href>
          <d:propstat>
            <d:prop>
              <d:getetag>"etag-#{uid}"</d:getetag>
              <c:calendar-data>#{ics}</c:calendar-data>
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
        </d:response>
      XML
    end.join("\n")

    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        #{events_xml}
      </d:multistatus>
    XML
  end

  def sync_token_response
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:" xmlns:cs="http://calendarserver.org/ns/">
        <d:response>
          <d:href>/calendars/personal/</d:href>
          <d:propstat>
            <d:prop>
              <d:sync-token>https://caldav.icloud.com/sync/token-updated</d:sync-token>
              <cs:getctag>ctag-updated</cs:getctag>
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
        </d:response>
      </d:multistatus>
    XML
  end

  def ctag_response(ctag, privileges: nil)
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:" xmlns:cs="http://calendarserver.org/ns/">
        <d:response>
          <d:href>/calendars/personal/</d:href>
          <d:propstat>
            <d:prop>
              <cs:getctag>#{ctag}</cs:getctag>
              #{privileges_xml(privileges)}
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
          #{'<d:propstat><d:prop><d:current-user-privilege-set/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>' unless privileges}
        </d:response>
      </d:multistatus>
    XML
  end

  def delta_sync_response(sync_token, deleted_uids, changed_events)
    deleted_xml = deleted_uids.map do |uid|
      <<~XML
        <d:response>
          <d:href>/calendars/#{uid}.ics</d:href>
          <d:status>HTTP/1.1 404 Not Found</d:status>
        </d:response>
      XML
    end.join("\n")

    changed_xml = changed_events.map do |event|
      uid = event[:uid]
      summary = event[:summary] || "Changed Event"

      ics = <<~ICS
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:#{uid}
        DTSTART:#{1.hour.from_now.strftime("%Y%m%dT%H%M%SZ")}
        DTEND:#{2.hours.from_now.strftime("%Y%m%dT%H%M%SZ")}
        SUMMARY:#{summary}
        END:VEVENT
        END:VCALENDAR
      ICS

      <<~XML
        <d:response>
          <d:href>/calendars/#{uid}.ics</d:href>
          <d:propstat>
            <d:prop>
              <d:getetag>"etag-#{uid}"</d:getetag>
              <c:calendar-data>#{ics}</c:calendar-data>
            </d:prop>
            <d:status>HTTP/1.1 200 OK</d:status>
          </d:propstat>
        </d:response>
      XML
    end.join("\n")

    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
        #{deleted_xml}
        #{changed_xml}
        <d:sync-token>https://caldav.icloud.com/sync/token-after-delta</d:sync-token>
      </d:multistatus>
    XML
  end

  def empty_multistatus_response
    <<~XML
      <?xml version="1.0" encoding="UTF-8"?>
      <d:multistatus xmlns:d="DAV:">
      </d:multistatus>
    XML
  end
end
