# frozen_string_literal: true

require "net/imap"

module MailsHelper
  # A mail that came as text only, with its addresses as links (querystring and all,
  # the way the CLI and the API make them); they open in another tab
  def mail_plain_text(text)
    Mcp::Text.link(text.to_s, attributes: ' target="_blank" rel="noopener noreferrer"').html_safe # Text.link escapes everything it does not write itself
  end

  # Emails are designed for a light page, so they keep one in dark mode too (like other
  # mail clients); the host page frames them on a light surface instead of recoloring them.
  MAIL_FRAME_STYLES = <<~CSS
    :root { color-scheme: light; }
    body {
      margin: 0;
      padding: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, Helvetica, Arial, sans-serif;
      font-size: 15px;
      line-height: 1.55;
      color: #1d1d1f;
      background: #fff;
      word-wrap: break-word;
      overflow-wrap: break-word;
    }
    body > :first-child { margin-top: 0; }
    body > :last-child { margin-bottom: 0; }
    a { color: #0071e3; }
    img { max-width: 100%; height: auto; }
    table { max-width: 100%; }
    table.mail-table { border-collapse: collapse; }
    table.mail-table td, table.mail-table th { border: 1px solid #d2d2d7; padding: 4px 8px; vertical-align: top; }
    table.mail-table p { margin: 0; }
    pre { white-space: pre-wrap; overflow-x: auto; }
    blockquote {
      margin: 0.5em 0;
      padding-left: 1em;
      border-left: 3px solid #d2d2d7;
      color: #6e6e73;
    }
    /* What a mail quotes at its end, folded behind three dots (Mails::TrailingQuote) */
    details.mail-quote { margin: 0.75em 0 0; }
    details.mail-quote > summary {
      display: inline-flex; align-items: center; justify-content: center;
      height: 20px; padding: 0 8px; border-radius: 999px;
      background: #ededf0; color: #6e6e73; cursor: pointer; list-style: none;
    }
    details.mail-quote > summary::-webkit-details-marker { display: none; }
    details.mail-quote > summary:hover { background: #e2e2e6; color: #1d1d1f; }
    details.mail-quote > summary:focus-visible { outline: 2px solid #0071e3; outline-offset: 2px; }
    details.mail-quote[open] > summary { margin-bottom: 0.75em; }
  CSS

  # Until the reader asks for images, nothing loads from outside the email. CSS url()s in
  # <style> survive sanitizing and would otherwise still work as tracking pixels. The
  # pictures a mail carries come from its tool's downloads (`images_from`), and from
  # nowhere else on this server: a mail can't point a picture at a page that does something.
  def mail_frame_policy(images_from = nil)
    %(<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data: cid:#{" #{images_from}" if images_from}; style-src 'unsafe-inline'; font-src data:">)
  end

  # Where a tool's files are downloaded from, as the frame's policy names it
  def mail_images_from(tool)
    "#{request.base_url}#{tool_path(tool)}/file_downloads/"
  end

  # The page a mail is in its frame (srcdoc), which runs no scripts
  def mail_frame_document(body, remote_content: false, styles: nil, images_from: nil)
    "<!DOCTYPE html><html><head><meta charset=\"utf-8\">#{mail_frame_policy(images_from) unless remote_content}<base target=\"_blank\"><style>#{MAIL_FRAME_STYLES}#{styles}</style></head><body>#{body}</body></html>"
  end

  def mail_body_html(message, fold_quote: false)
    sanitized = Mails::ReadableHtml.from(message) { |image| file_download_path(message.account.tool, image.file) }
    fold_quote ? Mails::TrailingQuote.fold_html(sanitized) : sanitized
  end

  # A mail of text's quote at its end, behind a button of three dots (Mails::TrailingQuote)
  def mail_quote_fold(quote)
    tag.details(class: "mail-quote") do
      tag.summary(render("shared/icon", name: "more-horizontal", size: 14), class: "mail-quote-toggle",
        title: Mails::TrailingQuote::LABEL, aria: { label: Mails::TrailingQuote::LABEL }) +
        tag.div(mail_plain_text(quote), class: "mail-quote-text")
    end
  end

  # The built-in folders to switch between, with the counts that show as a badge. Junk
  # only for an account whose server has a junk folder (junk_unread is nil without one).
  def mail_folders(inbox_unread:, drafts_count:, trash_count:, junk_unread: nil)
    [
      { key: "inbox",   label: _("Inbox"), icon: "inbox",    badge: inbox_unread },
      { key: "drafts",  label: _("Drafts"),  icon: "file-pen", badge: drafts_count },
      { key: "starred", label: _("Starred"), icon: "star" },
      { key: "sent",    label: _("Sent"),  icon: "send" },
      { key: "archive", label: _("Archive"), icon: "archive" },
      ({ key: "junk",   label: _("Junk"),  icon: "shield-alert", badge: junk_unread } if junk_unread),
      { key: "trash",   label: _("Trash"), icon: "trash-2",  badge: trash_count }
    ].compact
  end

  # The frame a conversation is read in, beside its list. One per mailbox: two can
  # be on a page (tiles in the workspace's own page), and a link finds its frame by id.
  def mail_frame_id(tool = @tool)
    "mail-content-#{tool.id}"
  end

  # A folder's name as it was given. The server has it in modified UTF-7 (RFC 3501, 5.1.3),
  # where "Büro" is "B&APw-ro" and "&" is "&-", and some servers have it inside the inbox,
  # as "INBOX.Büro". That stays the folder's name for the server and in links; this is the
  # name to show.
  # A search's query, where it looks and its order, for a link that keeps them; `changes`
  # replace one (nil for the default: every folder, best match first)
  def mail_search_params(**changes)
    query = @searching ? @search_query.raw : params[:q].presence
    return {} if query.blank?

    { q: query, in: (@searching_in unless @searching_in == "all"), sort: (@sort if @sort == "date" && (!@search_query || @search_query.text?)) }.merge(changes).compact
  end

  VIEW_LABELS = { "inbox" => [ "Inbox", "inbox" ], "drafts" => [ "Drafts", "file-pen" ], "starred" => [ "Starred", "star" ],
                  "sent" => [ "Sent", "send" ], "archive" => [ "Archive", "archive" ], "junk" => [ "Junk", "shield-alert" ],
                  "trash" => [ "Trash", "trash-2" ] }.freeze

  # A view of the mail page or one of the account's own folders, by its shown name (a
  # subfolder by its own part) and its icon
  def mail_view_name(view)
    (label = VIEW_LABELS.dig(view, 0)) ? _(label) : mail_folder_name(view).split("/").last
  end

  def mail_view_icon(view)
    VIEW_LABELS.dig(view, 1) || "folder"
  end

  def mail_folder_name(folder, account: @tool&.mail_account)
    name = account ? account.folder_without_prefix(folder) : folder.to_s
    Net::IMAP.decode_utf7(name).scrub
  rescue StandardError
    name || folder.to_s
  end

  # The account's own folders as the server nests them: in alphabetical order, each
  # subfolder under its parent and named by its own part ("Clients/Acme" is Acme)
  def mail_folder_tree(folders, unread_counts: {})
    # The server separates the levels with a / or a ., depending on the server
    parents = folders.index_with do |folder|
      folders.select { |other| other != folder && folder.start_with?("#{other}/", "#{other}.") }.max_by(&:length)
    end

    branch = ->(parent, depth) do
      folders.select { |folder| parents[folder] == parent }.sort_by { |folder| ActiveSupport::Inflector.transliterate(mail_folder_name(folder)).downcase }.flat_map do |folder|
        label = mail_folder_name(parent ? folder.delete_prefix(parent)[1..] : folder)
        [ { key: folder, label: label, name: mail_folder_name(folder), icon: "folder", depth: depth, badge: unread_counts[folder].to_i }, *branch.(folder, depth + 1) ]
      end
    end
    branch.(nil, 0)
  end

  # The mail a reply answers, by the Message-ID the reply names: this account's own mail
  # only, and not a draft
  def mail_answered(message_id, account: @mail_account)
    account.messages.not_draft.find_by(message_id: message_id) if message_id.present?
  end

  # Who a message went to, by the header they are in, each with the name they are known by
  # (names: Mails::Account#names_in, once for a conversation). A header nobody is in is left out.
  def mail_recipients(message, names)
    { "To" => message.to_addresses_list, "Cc" => message.cc_addresses_list, "Bcc" => message.bcc_addresses_list }.filter_map do |header, addresses|
      people = addresses.map do |address|
        recipient = Mails::Recipient.from(address.to_s)
        recipient.with(name: recipient.name || names[recipient.address.downcase])
      end
      [ header, people ] if people.any?
    end.to_h
  end

  # What a screen reader hears after a recipient's name
  def recipient_more(recipient)
    return _(", not a valid address") unless recipient.valid?

    recipient.name.present? ? ", #{recipient.address}" : ""
  end

  # Two letters for someone who is only a name and an address
  def recipient_initials(suggestion)
    words = suggestion.name.to_s.scan(/[[:alnum:]]+/)
    words = [ suggestion.address ] if words.empty?
    (words.size > 1 ? words.first[0] + words.last[0] : words.first[0]).upcase
  end

  # Why a mailbox isn't updated, in a line above its list: since when, and why in words
  def mail_sync_problem(account)
    since = account.last_synced_at
    lead = if since.nil? then _("Couldn't get mail")
    elsif since.in_time_zone.to_date == Time.zone.today then _("Not updated since %{time}", time: format_time(since))
    else _("Not updated since %{time}", time: format_datetime(since))
    end

    "#{lead}: #{Mails::ConnectionProblem.in_words(account.sync_error)}"
  end

  def mail_target_files_tools
    @mail_target_files_tools ||= current_user.sidebar_tools
      .joins(:tool_type).where(tool_types: { slug: "files" })
      .includes(:tool_type).to_a
  end

  MAIL_NOTE_STATUS_VARIANTS = {
    "picked_up" => :default,
    "waiting_on_us" => :warning,
    "waiting_on_other" => :muted,
    "done" => :success
  }.freeze

  MAIL_NOTE_TAGS = %w[p br strong em del code pre blockquote ul ol li a].freeze
  MAIL_NOTE_ATTRIBUTES = %w[href title].freeze

  def mail_note_status_label(status)
    case status
    when "picked_up"            then _("Picked up")
    when "waiting_on_us"        then _("Waiting on us")
    when "waiting_on_other"     then _("Waiting on other")
    when "done"                 then _("Done")
    when ::Mails::Note::CLEAR_STATUS then _("Status cleared")
    end
  end

  def mail_board_column_label(column_key)
    ::Mails::Board.column_label(column_key)
  end

  def mail_thread_entries(messages, notes)
    items = messages.each_with_index.map do |message, index|
      [ message.sent_at || message.created_at || Time.at(0), 0, index, :message, message ]
    end
    Array(notes).each_with_index do |note, index|
      items << [ note.created_at || Time.at(0), 1, index, :note, note ]
    end
    items.sort_by! { |time, kind_order, index, _, _| [ time, kind_order, index ] }
    items.map { |_, _, _, kind, record| [ kind, record ] }
  end

  def mail_note_author(note)
    if note.agent?
      owner = note.user&.first_name || _("a former member")
      "#{poster_name(note)} #{_("for %{name}", name: owner)}"
    elsif note.via.present?
      "#{poster_name(note)} #{_("via %{via}", via: note.via)}"
    else
      author_name(note.user)
    end
  end

  # How a note starts, as a closed note's line shows it: the text it reads as, never its markdown
  def mail_note_snippet(text)
    strip_tags(mail_note_html(text)).squish
  end

  # A note that only set a status, as the one line it is in the conversation
  def mail_note_status_change_text(note)
    author = tag.span(poster_name(note), class: "mail-note-who")
    if note.clears_status?
      _("%{author} cleared the status", author: author)
    else
      _("%{author} set the status to %{status}", author: author, status: mail_note_status_label(note.status))
    end
  end

  def mail_note_status_variant(status, stale: false)
    return :muted if stale

    MAIL_NOTE_STATUS_VARIANTS.fetch(status, :muted)
  end

  def mail_note_status_chip(status, stale: false)
    badge = render("components/badge",
      text: mail_note_status_label(status),
      variant: mail_note_status_variant(status, stale: stale),
      size: :sm)
    return badge unless stale

    tag.span(class: "mail-note-status is-stale") do
      badge + tag.span("· #{_("new reply")}", class: "mail-note-stale-hint")
    end
  end

  def mail_label_search_path(tool, name)
    tool_mails_path(tool, q: ::Mails::SearchQuery.format_token("label", name))
  end

  # Short markdown on an internal mail note, rendered safely without raw HTML or external images
  def mail_note_html(text)
    html = Commonmarker.to_html(
      text.to_s,
      options: {
        render: { unsafe: false, escape: true, hardbreaks: true },
        extension: { header_ids: nil, strikethrough: true, autolink: true, table: false, tasklist: false }
      },
      plugins: Markdown::COMMONMARKER_PLUGINS
    ).strip

    safe = sanitize(html, tags: MAIL_NOTE_TAGS, attributes: MAIL_NOTE_ATTRIBUTES)
    fragment = Nokogiri::HTML5.fragment(safe.to_s)
    fragment.css("a").each do |link|
      if link["href"].blank?
        link.replace(link.children)
      else
        link["target"] = "_blank"
        link["rel"] = "noopener noreferrer"
      end
    end
    fragment.to_html.html_safe
  end
end
