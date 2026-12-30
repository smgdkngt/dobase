# frozen_string_literal: true

require "test_helper"

class DocumentSyncChannelTest < ActionCable::Channel::TestCase
  setup do
    @document = docs_documents(:meeting_notes)
    @document.updates.delete_all
    DocumentPresence.reset!
    @document.update!(content: "<p>Meeting notes from Tuesday</p>")
    stub_connection current_user: users(:one)
  end

  test "the first page to arrive is handed the text to build the shared copy from" do
    subscribe_to @document

    sync = transmissions.last
    assert_equal "sync", sync["type"]
    assert_equal [], sync["updates"]
    assert_includes sync["seed"], "Meeting notes from Tuesday"
  end

  test "everyone after joins the copy that page made, and gets no text of their own" do
    subscribe_to @document
    perform :apply_update, update: Base64.strict_encode64("\x01\x02"), origin: "abc"
    unsubscribe
    subscribe_to @document

    assert_nil transmissions.last["seed"]
    assert_equal [ Base64.strict_encode64("\x01\x02") ], transmissions.last["updates"]
  end

  test "a page that leaves before it built the shared copy passes the text on to the next" do
    subscribe_to @document
    copy = transmissions.last["generation"]
    unsubscribe
    subscribe_to @document

    assert_includes transmissions.last["seed"], "Meeting notes from Tuesday"
    # Should the first page come back, what it made by itself is not this copy
    assert_not_equal copy, transmissions.last["generation"]
  end

  test "a document nothing was written in is nobody's to build" do
    document = docs_documents(:empty_document)
    subscribe_to document

    assert_equal "", transmissions.last["seed"]
    assert_empty document.updates

    assert_no_changes -> { document.reload.shared_copy_generation } do
      unsubscribe
    end
  end

  test "neither is one that was emptied" do
    @document.update!(content: "<p><br></p>")
    subscribe_to @document

    assert_empty @document.updates

    assert_no_changes -> { @document.reload.shared_copy_generation } do
      unsubscribe
    end
  end

  test "someone leaving a copy that another page is building leaves it be" do
    subscribe_to @document
    stub_connection current_user: users(:one)
    subscribe_to @document

    assert_no_changes -> { @document.reload.shared_copy_generation } do
      unsubscribe
    end
    assert @document.updates.exists?(seed: true)
  end

  test "who is taken off the tool writes nothing more, also on a line that is still open" do
    document, person = shared_document
    stub_connection current_user: person
    subscribe_to document
    perform :apply_update, update: Base64.strict_encode64("\x01\x02"), origin: "abc"
    assert_equal 1, document.updates.where("length(data) > 0").count

    document.tool.collaborators.where(user: person).delete_all
    assert_nothing_written_to document
  end

  test "a document in the trash is not written in by a page that still has it open" do
    subscribe_to @document
    perform :apply_update, update: Base64.strict_encode64("\x01\x02"), origin: "abc"
    @document.trash!

    assert_nothing_written_to @document
  end

  test "what a page calls itself is passed on, not whatever it sends along" do
    subscribe_to @document

    [ "a" * 10_000, { "a" => "b" } ].each do |origin|
      perform :apply_update, update: Base64.strict_encode64("\x01\x02"), origin: origin
      passed_on = JSON.parse(broadcasts(DocumentSyncChannel.broadcasting_for(@document)).last)["origin"]
      assert_kind_of String, passed_on
      assert_operator passed_on.length, :<=, DocumentSyncChannel::MAX_ORIGIN_LENGTH
    end
  end

  test "a change to a copy that has been thrown away is not kept, and its page is told to start over" do
    subscribe_to @document
    @document.reset_shared_copy!

    assert_no_difference -> { @document.updates.count } do
      assert_no_broadcasts(DocumentSyncChannel.broadcasting_for(@document)) do
        perform :apply_update, update: Base64.strict_encode64("\x01\x02"), origin: "abc"
      end
    end

    assert_equal({ "type" => "replaced" }, transmissions.last)
  end

  test "a merged copy of a copy that has been thrown away is not kept" do
    @document.updates.create!(data: "\x01")
    subscribe_to @document
    upto = transmissions.last["upto"]
    @document.reset_shared_copy!

    perform :merge_updates, snapshot: Base64.strict_encode64("\x09\x09"), upto: upto

    assert_empty @document.updates.reload
    assert_equal({ "type" => "replaced" }, transmissions.last)
  end

  test "a page is told which copy it joins" do
    @document.reset_shared_copy!
    subscribe_to @document

    assert_equal @document.reload.shared_copy_generation, transmissions.last["generation"]
  end

  test "a change is kept and passed on" do
    subscribe_to @document
    change = Base64.strict_encode64("\x01\x02")

    assert_difference -> { @document.updates.where(seed: false).count }, 1 do
      assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document),
        type: "update", update: change, origin: "abc") do
        perform :apply_update, update: change, origin: "abc"
      end
    end
  end

  test "a change too large to be typing is refused, and only its sender hears" do
    subscribe_to @document
    change = Base64.strict_encode64("x" * 2_000)

    stub_const(DocumentSyncChannel, :MAX_UPDATE_SIZE, 1_000) do
      assert_no_difference -> { @document.updates.where(seed: false).count } do
        assert_no_broadcasts(DocumentSyncChannel.broadcasting_for(@document)) do
          perform :apply_update, update: change, origin: "abc"
        end
      end
    end

    assert_equal({ "type" => "refused", "reason" => "This change is too large to share" }, transmissions.last)
  end

  test "a document that has grown too large takes no more changes" do
    subscribe_to @document
    @document.updates.create!(data: "x" * 900)

    stub_const(DocumentSyncChannel, :MAX_DOCUMENT_SIZE, 1_000) do
      assert_no_difference -> { @document.updates.count } do
        perform :apply_update, update: Base64.strict_encode64("y" * 200), origin: "abc"
      end
    end

    assert_equal({ "type" => "refused", "reason" => "This document is too large to share more changes" }, transmissions.last)
  end

  test "a demo over its storage budget takes no more changes" do
    subscribe_to @document

    in_demo_mode do
      stub_const(Demo, :STORAGE_BUDGET, 0) do
        assert_no_difference -> { @document.updates.count } do
          perform :apply_update, update: Base64.strict_encode64("y"), origin: "abc"
        end
      end
    end

    assert_equal "The demo is full right now", transmissions.last["reason"]
  end

  test "a merged copy larger than a document may be is not kept" do
    subscribe_to @document
    @document.updates.create!(data: "\x01")

    stub_const(DocumentSyncChannel, :MAX_DOCUMENT_SIZE, 100) do
      perform :merge_updates, snapshot: Base64.strict_encode64("z" * 200)
    end

    assert_equal [ "\x01" ], @document.updates.where(seed: false).pluck(:data)
  end

  test "a caret is passed on but never kept" do
    subscribe_to @document

    assert_no_difference -> { Docs::Update.count } do
      assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document),
        type: "awareness", awareness: "AQI=", origin: "abc", hello: false) do
        perform :move_caret, awareness: "AQI=", origin: "abc"
      end
    end
  end

  test "a page that just arrived asks for everyone's caret with its own" do
    subscribe_to @document

    assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document),
      type: "awareness", awareness: "AQI=", origin: "abc", hello: true) do
      perform :move_caret, awareness: "AQI=", origin: "abc", hello: "1"
    end
  end

  test "nonsense in place of a change is dropped" do
    subscribe_to @document

    assert_no_difference -> { Docs::Update.count } do
      perform :apply_update, update: "not base64!!", origin: "abc"
    end
  end

  test "a merged copy replaces everything its page had read" do
    3.times { @document.updates.create!(data: "\x01") }
    subscribe_to @document

    perform :merge_updates, snapshot: Base64.strict_encode64("\x09\x09"), upto: transmissions.last["upto"]

    assert_equal [ "\x09\x09" ], @document.updates.oldest_first.pluck(:data)
    assert @document.updates.exists?(seed: true)
  end

  test "a merged copy leaves what came in after its page read the pile" do
    @document.updates.create!(data: "\x01")
    subscribe_to @document
    @document.updates.create!(data: "\x02")

    perform :merge_updates, snapshot: Base64.strict_encode64("\x09\x09"), upto: transmissions.last["upto"]

    assert_equal [ "\x02", "\x09\x09" ], @document.updates.oldest_first.pluck(:data)
  end

  test "a merged copy that doesn't say how far its page had read is not kept" do
    @document.updates.create!(data: "\x01")
    subscribe_to @document

    perform :merge_updates, snapshot: Base64.strict_encode64("\x09\x09")

    assert_equal [ "\x01" ], @document.updates.oldest_first.pluck(:data)
  end

  test "a merged copy older than the one another page sent is not kept" do
    @document.updates.create!(data: "\x01")
    subscribe_to @document
    upto = transmissions.last["upto"]
    @document.updates.delete_all
    @document.updates.create!(data: "\x08", seed: true)

    perform :merge_updates, snapshot: Base64.strict_encode64("\x09\x09"), upto: upto

    assert_equal [ "\x08" ], @document.updates.oldest_first.pluck(:data)
  end

  test "having the document open says so, and closing it says so again" do
    subscribe_to @document

    assert_equal users(:one), @document.reload.locked_by

    unsubscribe

    assert_nil @document.reload.locked_by
  end

  test "when one of two people leaves, the document stays open in the other's name" do
    document = docs_documents(:shared_notes)
    subscribe_to document
    first = subscription
    stub_connection current_user: users(:two)
    subscribe_to document
    assert_equal users(:one), document.reload.locked_by

    assert_broadcast_on(DocumentChannel.broadcasting_for(document), type: "locked", user_name: users(:two).name, user_id: users(:two).id) do
      first.unsubscribe_from_channel
    end

    assert_equal users(:two), document.reload.locked_by
    assert document.locked?

    unsubscribe

    assert_nil document.reload.locked_by
  end

  test "what a page sent just before it left doesn't open the document again" do
    document = docs_documents(:shared_notes)
    subscribe_to document
    first = subscription
    stub_connection current_user: users(:two)
    subscribe_to document
    first.unsubscribe_from_channel
    left = subscription
    unsubscribe

    # Messages are handled beside each other, so the caret a page takes along can come after its leaving
    left.move_caret("awareness" => "AQI=", "origin" => "abc")
    left.still_here

    assert_nil document.reload.locked_by
  end

  test "someone who only reads along keeps the document open" do
    subscribe_to @document

    travel 4.minutes
    perform :still_here
    travel 4.minutes

    assert @document.reload.locked?
  end

  test "moving the caret keeps the document open" do
    subscribe_to @document

    travel 4.minutes
    perform :move_caret, awareness: "AQI=", origin: "abc"
    travel 4.minutes

    assert @document.reload.locked?
  end

  test "a document nobody has heard from in a while is no longer open" do
    subscribe_to @document

    travel 6.minutes

    assert_not @document.reload.locked?
  end

  test "closing one tab leaves the document open in the other" do
    subscribe_to @document
    DocumentPresence.connect(@document.id, users(:one).id) # a second tab

    unsubscribe

    assert_equal users(:one), @document.reload.locked_by
  end

  test "someone who can't reach the tool is turned away" do
    stub_connection current_user: User.create!(first_name: "Out", last_name: "Sider",
      email_address: "outsider-sync@example.com", password: "password123")

    subscribe_to @document

    assert subscription.rejected?
  end

  test "an editor without a schema version is refused" do
    subscribe document_id: @document.id

    assert subscription.rejected?
    assert_empty subscription.streams
    assert_empty transmissions
    assert_nil @document.reload.locked_by
    assert_equal 0, DocumentPresence.connections(@document.id, users(:one).id)
  end

  test "an editor with another schema version is refused" do
    [ nil, "", 1, DocumentSyncChannel::SCHEMA_VERSION + 1, "#{DocumentSyncChannel::SCHEMA_VERSION}a" ].each do |bad_version|
      subscribe document_id: @document.id, schema_version: bad_version

      assert subscription.rejected?, "expected schema_version #{bad_version.inspect} to be rejected"
      assert_empty subscription.streams
      assert_empty transmissions
    end
    assert_nil @document.reload.locked_by
  end

  test "schema version matches the editor controller constant" do
    source = Rails.root.join("app/javascript/controllers/document_editor_controller.js").read
    assert_match(/\bexport const SCHEMA_VERSION = #{DocumentSyncChannel::SCHEMA_VERSION}\b/, source)
  end

  private

  def shared_document
    tool = Tool.create!(name: "Plans", tool_type: tool_types(:docs), owner: users(:one))
    tool.collaborators.create!(user: users(:two), role: "collaborator")
    [ tool.documents.create!(title: "Plan", content: "<p>Plan</p>", created_by: users(:one)), users(:two) ]
  end

  def assert_nothing_written_to(document)
    assert_no_changes -> { document.updates.reload.order(:id).pluck(:id, :data, :seed) } do
      assert_no_broadcasts(DocumentSyncChannel.broadcasting_for(document)) do
        perform :apply_update, update: Base64.strict_encode64("\x03\x04"), origin: "abc"
        perform :merge_updates, snapshot: Base64.strict_encode64("\x05\x06"), upto: document.updates.maximum(:id)
      end
    end
    assert_equal({ "type" => "replaced" }, transmissions.last)
  end

  def subscribe_to(document)
    subscribe document_id: document.id, schema_version: DocumentSyncChannel::SCHEMA_VERSION
  end
end
