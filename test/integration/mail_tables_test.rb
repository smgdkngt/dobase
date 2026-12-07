# frozen_string_literal: true

require "test_helper"

class MailTablesTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  EDITOR_TABLE = '<p>Prices:</p><table class="mail-table" style="min-width: 50px"><colgroup><col style="min-width: 25px"><col style="min-width: 25px"></colgroup>' \
    '<tbody><tr><th colspan="1" rowspan="1"><p>Item</p></th><th colspan="1" rowspan="1"><p>Price</p></th></tr>' \
    '<tr><td colspan="1" rowspan="1"><p>Apples</p></td><td colspan="1" rowspan="1"><p>3</p></td></tr>' \
    '<tr><td colspan="2" rowspan="1"><p>Total 3</p></td></tr></tbody></table>'

  PASTED_TABLE = '<table border="0"><thead><tr><th>Plan</th><th>Seats</th></tr></thead>' \
    '<tbody><tr><td rowspan="2">Team</td><td>5</td></tr><tr><td>10</td></tr></tbody></table>'

  setup do
    sign_in_as users(:one)
    @tool = tools(:my_mail)
    @account = mails_accounts(:primary)
  end

  test "a draft with a table keeps it when it is saved and when it saves itself" do
    post tool_mail_drafts_path(@tool), params: { to: "friend@example.com", subject: "Prices", body: EDITOR_TABLE }
    draft = Mails::Message.drafts.order(:created_at).last
    assert_equal shape(EDITOR_TABLE), shape(draft.body_html)

    patch tool_mail_draft_path(@tool, draft), params: { subject: "Prices", body: PASTED_TABLE, autosave: "1" },
      headers: { "Accept" => "application/json" }
    assert_response :ok
    assert_equal shape(PASTED_TABLE), shape(draft.reload.body_html)
  end

  test "a draft made through the API with a table keeps it" do
    post tool_mail_drafts_path(@tool), headers: api_headers(users(:one)), as: :json,
      params: { to: "friend@example.com", subject: "Prices", body: PASTED_TABLE, body_format: "html" }

    assert_response :created
    assert_equal shape(PASTED_TABLE), shape(response.parsed_body["body_html"])
  end

  test "a draft written in markdown through the API has its table, marked as the editor's" do
    post tool_mail_drafts_path(@tool), headers: api_headers(users(:one)), as: :json,
      params: { to: "friend@example.com", subject: "Prices", body_format: "markdown",
                body: "Our prices:\n\n| Flavour | Price |\n|---|---|\n| Cosmic Crunch | 4.50 |\n" }

    assert_response :created
    table = Nokogiri::HTML5.fragment(response.parsed_body["body_html"]).at_css("table")
    assert_equal Mails::OutgoingHtml::TABLE_CLASS, table["class"]
    assert_equal [ %w[Flavour Price], [ "Cosmic Crunch", "4.50" ] ], table.css("tr").map { |row| row.css("th, td").map(&:text) }
  end

  test "markdown elsewhere stays without tables" do
    assert_not_includes Markdown.to_html("| a | b |\n|---|---|\n| 1 | 2 |\n"), "<table"
  end

  test "the server's copy of a draft has its table, with lines on the cells the editor made" do
    draft = mails_messages(:draft_message)
    draft.update!(body_html: EDITOR_TABLE)

    html = Mail.new(ImapSyncService.new(@account).send(:build_raw_email, draft)).html_part.decoded

    assert_equal shape(EDITOR_TABLE), shape(html)
    table = Nokogiri::HTML5.fragment(html).at_css("table")
    assert_includes table["style"], "border-collapse:collapse"
    assert table.css("td, th").all? { |cell| cell["style"] == Mails::OutgoingHtml::CELL_STYLE }
    assert table.css("td p, th p").all? { |paragraph| paragraph["style"] == "margin:0" }
  end

  test "mail that is sent has its table, and a table it didn't make keeps its own look" do
    smtp = SmtpTestHelper::FakeSmtp.new
    service = SmtpSendService.new(@account)
    service.define_singleton_method(:build_smtp) { smtp }

    service.send_email(to: [ "friend@example.com" ], subject: "Prices", body: "Prices", body_html: EDITOR_TABLE + PASTED_TABLE)

    html = Mail.new(smtp.deliveries.sole[:message]).html_part.decoded
    assert_equal shape(EDITOR_TABLE + PASTED_TABLE), shape(html)
    pasted = Nokogiri::HTML5.fragment(html).css("table").last
    assert_nil pasted["style"]
    assert pasted.css("td, th").none? { |cell| cell["style"] }
  end

  test "a reply quotes a table whole" do
    original = mails_messages(:inbox_read)
    original.update!(body_html: PASTED_TABLE)
    draft = mails_messages(:draft_message)
    draft.update!(quoted_message: original, in_reply_to: original.message_id)

    assert_equal shape(PASTED_TABLE), shape(Mails::Quote.of(draft).to_html)
  end

  private

  def shape(html)
    Nokogiri::HTML5.fragment(html).css("table").map do |table|
      table.css("tr").map { |row| row.css("td, th").map { |cell| [ cell.name, cell.text.strip, cell["colspan"].to_i.clamp(1, 99), cell["rowspan"].to_i.clamp(1, 99) ] } }
    end
  end
end
