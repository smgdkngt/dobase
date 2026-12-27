# frozen_string_literal: true

require "test_helper"
require "webmock/minitest"

module Rooms
  class EndAccessJobTest < ActiveJob::TestCase
    LIVEKIT_ENV = {
      "LIVEKIT_URL" => "wss://room.example.com", "LIVEKIT_API_KEY" => "devkey",
      "LIVEKIT_API_SECRET" => "devsecret", "LIVEKIT_ROOM_PREFIX" => "demo-"
    }.freeze
    API = "https://room.example.com/twirp/livekit.RoomService"

    setup do
      WebMock.disable_net_connect!
      @previous_env = LIVEKIT_ENV.keys.index_with { |key| ENV[key] }
      ENV.update(LIVEKIT_ENV)
      @tool = tools(:my_room)
      @user = users(:two)
    end

    teardown do
      ENV.update(@previous_env)
      WebMock.allow_net_connect!
    end

    test "takes someone without access out of the call" do
      removal = stub_api("RemoveParticipant").with do |request|
        participant = LiveKit::Proto::RoomParticipantIdentity.decode(request.body)
        participant.room == "demo-room-#{@tool.id}" && participant.identity == @user.id.to_s
      end

      EndAccessJob.perform_now(@tool.id, @user.id)

      assert_requested removal
    end

    test "leaves someone who was let in again where they are" do
      @tool.collaborators.create!(user: @user, role: "collaborator")

      EndAccessJob.perform_now(@tool.id, @user.id)

      assert_not_requested :post, /room\.example\.com/
    end

    test "takes a deactivated person out, though they are still on the tool" do
      @tool.collaborators.create!(user: @user, role: "collaborator")
      @user.update!(deactivated_at: Time.current)
      removal = stub_api("RemoveParticipant")

      EndAccessJob.perform_now(@tool.id, @user.id)

      assert_requested removal
    end

    test "ends the whole call of a tool in the trash, and not of one that was restored" do
      deletion = stub_api("DeleteRoom").with do |request|
        LiveKit::Proto::DeleteRoomRequest.decode(request.body).room == "demo-room-#{@tool.id}"
      end

      EndAccessJob.perform_now(@tool.id)
      assert_not_requested deletion

      @tool.soft_delete!
      EndAccessJob.perform_now(@tool.id)
      assert_requested deletion
    end

    test "is done when they aren't in a call" do
      stub_request(:post, "#{API}/RemoveParticipant")
        .to_return(status: 404, headers: { "Content-Type" => "application/json" }, body: { code: "not_found", msg: "participant does not exist" }.to_json)

      EndAccessJob.perform_now(@tool.id, @user.id)

      assert_no_enqueued_jobs
    end

    test "a video server that doesn't answer for a while doesn't end the looking" do
      stub_request(:post, "#{API}/RemoveParticipant").to_timeout

      EndAccessJob.perform_later(@tool.id, @user.id, again: 1)
      3.times { perform_enqueued_jobs }
      assert_equal [ [ @tool.id, @user.id, { again: 2 } ] ], enqueued_jobs.map { |job| ActiveJob::Arguments.deserialize(job["arguments"]) }
      clear_enqueued_jobs

      EndAccessJob.perform_later(@tool.id, @user.id)
      3.times { perform_enqueued_jobs }
      assert_no_enqueued_jobs
    end

    test "looks again for as long as someone keeps coming back, and no longer" do
      stub_api("RemoveParticipant")
      EndAccessJob.perform_now(@tool.id, @user.id)
      assert_no_enqueued_jobs

      freeze_time do
        EndAccessJob.perform_now(@tool.id, @user.id, again: 1)
        assert_enqueued_with(job: EndAccessJob, args: [ @tool.id, @user.id, { again: 2 } ], at: Room::CHECK_AGAIN_AFTER.from_now)
      end
      clear_enqueued_jobs
      EndAccessJob.perform_now(@tool.id, @user.id, again: EndAccessJob::MOST_LOOKS)
      assert_no_enqueued_jobs

      stub_request(:post, "#{API}/RemoveParticipant")
        .to_return(status: 404, headers: { "Content-Type" => "application/json" }, body: { code: "not_found", msg: "participant does not exist" }.to_json)
      EndAccessJob.perform_now(@tool.id, @user.id, again: 1)
      assert_no_enqueued_jobs
    end

    test "does nothing without a video server" do
      ENV.delete("LIVEKIT_URL")

      EndAccessJob.perform_now(@tool.id, @user.id)

      assert_not_requested :post, /room\.example\.com/
    end

    test "a video server that can't be reached is tried a few times and never raises" do
      removal = stub_request(:post, "#{API}/RemoveParticipant").to_timeout

      assert_nothing_raised do
        perform_enqueued_jobs { EndAccessJob.perform_later(@tool.id, @user.id) }
      end

      assert_requested removal, times: 3
    end

    test "a video server that refuses is tried a few times and never raises" do
      removal = stub_request(:post, "#{API}/RemoveParticipant").to_return(status: 503, body: "Unavailable")

      assert_nothing_raised do
        perform_enqueued_jobs { EndAccessJob.perform_later(@tool.id, @user.id) }
      end

      assert_requested removal, times: 3
    end

    private

    def stub_api(method)
      stub_request(:post, "#{API}/#{method}").to_return(status: 200, headers: { "Content-Type" => "application/protobuf" }, body: "")
    end
  end
end
