# frozen_string_literal: true

require "test_helper"

class MailsHelperTest < ActionView::TestCase
  test "a mail in text only has its addresses as links, querystring and all, and nothing else as markup" do
    html = mail_plain_text("So: https://bo.example.com/feeds/feed-3ff8.csv?token=AbC123&x=1.\n<b>Sem</b>")

    link = Nokogiri::HTML5.fragment(html).at_css("a")
    assert_equal "https://bo.example.com/feeds/feed-3ff8.csv?token=AbC123&x=1", link["href"]
    assert_equal "https://bo.example.com/feeds/feed-3ff8.csv?token=AbC123&x=1", link.text
    assert_equal "_blank", link["target"]
    assert_includes html, ".\n&lt;b&gt;Sem&lt;/b&gt;"
  end

  test "folders are shown as the server nests them, in alphabetical order" do
    folders = [ "Notes", "sem archive/Invoices", "DectDirect.nl", "sem archive", "Notes/Archive", "INBOX.Clients", "INBOX.Clients.Acme" ]

    assert_equal [
      [ "DectDirect.nl", "DectDirect.nl", 0 ],
      [ "INBOX.Clients", "INBOX.Clients", 0 ],
      [ "INBOX.Clients.Acme", "Acme", 1 ],
      [ "Notes", "Notes", 0 ],
      [ "Notes/Archive", "Archive", 1 ],
      [ "sem archive", "sem archive", 0 ],
      [ "sem archive/Invoices", "Invoices", 1 ]
    ], mail_folder_tree(folders).map { |folder| folder.values_at(:key, :label, :depth) }
  end

  test "folders the server keeps inside the inbox show by their own names" do
    account = mails_accounts(:primary)
    folders = [ "INBOX.Templates", "INBOX.blorpo", "INBOX.Clients.Acme", "INBOX.Clients", "INBOX.B&APw-ro" ]
    account.update!(folder_prefix: "INBOX.", synced_folders: [ "INBOX", "Sent", *folders ].to_json)
    @tool = account.tool

    assert_equal [
      [ "INBOX.blorpo", "blorpo", "blorpo", 0 ],
      [ "INBOX.B&APw-ro", "Büro", "Büro", 0 ],
      [ "INBOX.Clients", "Clients", "Clients", 0 ],
      [ "INBOX.Clients.Acme", "Acme", "Clients.Acme", 1 ],
      [ "INBOX.Templates", "Templates", "Templates", 0 ]
    ], mail_folder_tree(folders).map { |folder| folder.values_at(:key, :label, :name, :depth) }
  end

  # Servers name folders in modified UTF-7 (RFC 3501, 5.1.3): "&" is "&-", other letters are encoded

  test "a folder shows by the name it was given, and keeps the server's name as its key" do
    folders = [ "B&APw-ro", "Facturen &- bonnen", "Klanten", "Klanten/Caf&AOk-", "&AMk-cole" ]

    assert_equal [
      [ "B&APw-ro", "Büro", "Büro", 0 ],
      [ "&AMk-cole", "École", "École", 0 ],
      [ "Facturen &- bonnen", "Facturen & bonnen", "Facturen & bonnen", 0 ],
      [ "Klanten", "Klanten", "Klanten", 0 ],
      [ "Klanten/Caf&AOk-", "Café", "Klanten/Café", 1 ]
    ], mail_folder_tree(folders).map { |folder| folder.values_at(:key, :label, :name, :depth) }
  end

  test "a folder name that isn't modified UTF-7 shows as it is" do
    names = [ "Work (old)", "R&D", "Caf&AOk", "Büro", "Bad &AOk!-", "" ]

    assert_equal names, names.map { |name| mail_folder_name(name) }
    assert_equal "", mail_folder_name(nil)
  end

  test "mail_thread_entries interleaves messages and notes chronologically with messages before notes on ties" do
    t1 = Time.utc(2026, 6, 1, 9, 0)
    t2 = Time.utc(2026, 6, 1, 10, 0)
    t3 = Time.utc(2026, 6, 1, 11, 0)

    msg1 = Mails::Message.new(subject: "First", sent_at: t1)
    msg2 = Mails::Message.new(subject: "Second", sent_at: t2)
    msg3 = Mails::Message.new(subject: "Third", sent_at: t3)
    note_same = Mails::Note.new(body: "Right after first", created_at: t1)
    note_between = Mails::Note.new(body: "Between 2 and 3", created_at: t2 + 30.minutes)
    note_after = Mails::Note.new(body: "After third", created_at: t3 + 10.minutes)

    entries = mail_thread_entries([ msg1, msg2, msg3 ], [ note_same, note_between, note_after ])

    assert_equal [
      [ :message, msg1 ],
      [ :note, note_same ],
      [ :message, msg2 ],
      [ :note, note_between ],
      [ :message, msg3 ],
      [ :note, note_after ]
    ], entries
  end
end
