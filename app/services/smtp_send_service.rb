# frozen_string_literal: true

require "net/smtp"

class SmtpSendService
  class SendError < StandardError; end
  # The mail server wasn't reached, so nothing went out and sending again is safe
  class Unreachable < SendError; end
  # The account asks for encryption and the server offers none, so nothing went out. Trying
  # again doesn't help: someone has to look at the settings.
  class NotEncrypted < SendError; end

  # Mails::ConnectionProblem has it in the reader's language
  NOT_ENCRYPTED = "The mail server offers no encryption (STARTTLS), so no password or mail was sent. " \
                  "Check the server name and port, or try port 465. With STARTTLS switched off, both are sent unencrypted."

  # Mail to nobody: what every way of sending says when To, Cc and Bcc hold no address
  NO_RECIPIENTS = "Add a recipient: To, Cc or Bcc is empty."

  # Failures to find or connect to the mail server, which may pass
  UNREACHABLE = [ RemoteHost::LookupFailed, SocketError, Net::OpenTimeout, Errno::ECONNREFUSED,
                  Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::ETIMEDOUT ].freeze

  # Common MIME types for attachments
  MIME_TYPES = {
    # Documents
    ".pdf" => "application/pdf",
    ".doc" => "application/msword",
    ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ".xls" => "application/vnd.ms-excel",
    ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ".ppt" => "application/vnd.ms-powerpoint",
    ".pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    ".txt" => "text/plain",
    ".csv" => "text/csv",
    ".rtf" => "application/rtf",
    ".odt" => "application/vnd.oasis.opendocument.text",
    ".ods" => "application/vnd.oasis.opendocument.spreadsheet",
    # Images
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".png" => "image/png",
    ".gif" => "image/gif",
    ".bmp" => "image/bmp",
    ".webp" => "image/webp",
    ".svg" => "image/svg+xml",
    ".ico" => "image/x-icon",
    # Archives
    ".zip" => "application/zip",
    ".rar" => "application/vnd.rar",
    ".7z" => "application/x-7z-compressed",
    ".tar" => "application/x-tar",
    ".gz" => "application/gzip",
    # Audio/Video
    ".mp3" => "audio/mpeg",
    ".wav" => "audio/wav",
    ".mp4" => "video/mp4",
    ".avi" => "video/x-msvideo",
    ".mov" => "video/quicktime",
    # Code/Data
    ".json" => "application/json",
    ".xml" => "application/xml",
    ".html" => "text/html",
    ".css" => "text/css",
    ".js" => "application/javascript"
  }.freeze

  def initialize(email_account)
    @account = email_account
  end

  # A reply passes the message_id of the message it answers as in_reply_to.
  # inline_images are the pictures the HTML shows by cid: (a quote's, Mails::Quote#inline_images).
  # sent_copy is the mail as it's kept in Sent, when it's there already (the compose page's,
  # which shows in its conversation while it's sent): it goes out under its Message-ID.
  # quoted is the mail a reply or forward quotes, and sender who sent it (a job has
  # nobody asking): both only for the event that says the mail went out.
  def self.recipients?(*fields)
    fields.flatten.compact.any? { |address| address.to_s.strip.present? }
  end

  def send_email(to:, subject:, body:, body_html: nil, cc: nil, bcc: nil, attachments: nil, inline_images: nil, in_reply_to: nil,
                 sent_copy: nil, quoted: nil, sender: Current.user)
    # The last stop before the mail server, whichever way it came (the compose page's job, the API)
    raise SendError, NO_RECIPIENTS unless self.class.recipients?(to, cc, bcc)

    in_reply_to = in_reply_to.presence
    email = { to: to, subject: subject, body: body, body_html: body_html, cc: cc, bcc: bcc, attachments: attachments,
              inline_images: inline_images, in_reply_to: in_reply_to, references: references_for(in_reply_to),
              message_id: sent_copy&.message_id }

    mail = deliver(**email)
    file_sent_email(mail, sent_copy: sent_copy, quoted: quoted, sender: sender, **email)

    true
  end

  # Logs in and out again, for an account that isn't saved yet (Mails::ConnectionCheck).
  # Raises NotEncrypted, or what Net::SMTP raises: Net::SMTPAuthenticationError for a login the server turns down.
  def check_login(timeout:)
    smtp = build_smtp
    smtp.open_timeout = timeout
    smtp.read_timeout = timeout
    log_in(smtp) { true }
  end

  private

  def log_in(smtp, &block)
    smtp.start(@account.smtp_host, @account.username, @account.password, @account.smtp_auth.to_sym, &block)
  rescue Net::SMTPUnsupportedCommand
    # Net::SMTP raises this for a missing STARTTLS only, before it logs in
    raise NotEncrypted, NOT_ENCRYPTED
  end

  # The conversation up to the answered message, as far as it's known here, so mail
  # programs and the copy in Sent file the reply with it
  def references_for(in_reply_to)
    return unless in_reply_to

    @account.messages.find_by(message_id: in_reply_to)&.reply_references || in_reply_to
  end

  def deliver(**email)
    reached = false
    mail = build_mail(**email)

    log_in(build_smtp) do |server|
      reached = true
      # The addresses of To, Cc and Bcc, without the names the headers may give them
      server.send_message(mail.to_s, @account.email_address, mail.smtp_envelope_to)
    end

    mail
  rescue NotEncrypted
    raise
  rescue Net::SMTPError => e
    raise SendError, "Failed to send email: #{e.message}"
  rescue StandardError => e
    raise Unreachable, "Couldn't reach #{@account.smtp_host}: #{e.message}" if !reached && UNREACHABLE.any? { |error| e.is_a?(error) }
    raise SendError, "Error: #{e.message}"
  end

  # The email has gone out by now. Failing to keep contacts or the sent copy is
  # reported, not raised: callers would otherwise think the send failed and try again.
  # The sync puts a copy in the server's sent folder, for other mail programs.
  # The sent copy says it went out (Event). Mail from another mail program is said by the
  # sync that finds it in Sent (Mails::SyncEvents); this copy is found there by its
  # Message-ID, so a mail is said once.
  def file_sent_email(mail, quoted:, sender:, **email)
    record_contacts(to: email[:to], cc: email[:cc], bcc: email[:bcc])
    save_sent_email(mail, **email).record_sent(by: sender, quoted: quoted)
    SyncEmailsJob.perform_later(@account.id)
  rescue StandardError => error
    Rails.error.report(error, context: { mail_account_id: @account.id, message_id: mail.message_id })
  end

  def build_smtp
    addresses = RemoteHost.addresses!(@account.smtp_host)
    smtp = RemoteHost::Smtp.new(@account.smtp_host, @account.smtp_port, addresses: addresses)

    if @account.smtp_tls
      # set_params brings the system's certificate authorities and a host name check;
      # a bare context trusts no one, so every certificate failed to verify
      ssl_context = OpenSSL::SSL::SSLContext.new
      ssl_context.set_params(verify_mode: OpenSSL::SSL::VERIFY_PEER)

      # Port 465 is encrypted from the first byte. On any other port STARTTLS is required:
      # left optional, whoever sits on the line can take the offer out and read the password.
      if @account.smtp_port == Net::SMTP.default_tls_port
        smtp.enable_tls(ssl_context)
      else
        smtp.enable_starttls(ssl_context)
      end
    end

    smtp
  end

  def build_mail(to:, subject:, body:, body_html:, cc:, bcc:, attachments:, inline_images:, in_reply_to:, references:, message_id:)
    mail = Mail.new

    # The name is quoted where it has to be: "Acme, Inc." is one sender, not two
    mail.from = @account.display_name.present? ? Mail::Address.new(@account.email_address).tap { |address| address.display_name = @account.display_name }.to_s : @account.email_address
    names = @account.names_for([ *to, *cc, *bcc ].map { |recipient| Mails::Recipient.from(recipient).address })
    mail.to = with_names(to, names)
    mail.cc = with_names(cc, names) if cc.present?
    mail.bcc = with_names(bcc, names) if bcc.present?
    mail.subject = subject
    mail.date = Time.current
    mail.message_id = "<#{message_id || "#{SecureRandom.uuid}@#{@account.smtp_host}"}>"

    if in_reply_to
      answered = @account.messages.find_by(message_id: in_reply_to)&.id_on_server || in_reply_to
      mail.in_reply_to = answered if Mails::Message.fits_a_header?(answered)
      mail.references = references if references.present?
    end

    if body_html.present? && (attachments.present? || inline_images.present?)
      # The text and HTML are the message in two forms; attachments go next to them, not among them
      mail.part(content_type: "multipart/alternative") { |message| add_text_and_html(message, body, body_html) }
    elsif body_html.present? || attachments.present?
      add_text_and_html(mail, body, body_html)
    else
      mail.body = body
    end

    Array(attachments).each do |attachment|
      add_attachment(mail, attachment)
    end
    Mails::Quote.add_inline_images(mail, inline_images) if body_html.present?

    mail
  end

  # People get their mail under their name, as the account knows them: "Ann Lee <ann@example.com>"
  def with_names(recipients, names)
    Array(recipients).map do |recipient|
      recipient = Mails::Recipient.from(recipient)
      recipient.with(name: recipient.name || names[recipient.address.downcase]).to_s
    end.join(", ")
  end

  def add_text_and_html(message, text, html)
    message.text_part = Mail::Part.new(body: text, content_type: "text/plain; charset=UTF-8")
    message.html_part = Mail::Part.new(body: Mails::OutgoingHtml.from(html), content_type: "text/html; charset=UTF-8") if html.present?
  end

  def add_attachment(mail, attachment)
    filename, content, content_type = extract_attachment_data(attachment)
    return unless filename && content

    mail.add_file(
      filename: filename,
      content: content,
      content_type: content_type || mime_type_for(filename)
    )
  end

  def extract_attachment_data(attachment)
    case attachment
    when ActionDispatch::Http::UploadedFile
      # Uploaded file from form. Read twice: for the email and for the sent copy.
      attachment.rewind
      [
        attachment.original_filename,
        attachment.read,
        attachment.content_type
      ]
    when ActiveStorage::Blob
      # Active Storage blob
      [
        attachment.filename.to_s,
        attachment.download,
        attachment.content_type
      ]
    when ActiveStorage::Attached::One
      # Active Storage attached file
      return nil unless attachment.attached?
      blob = attachment.blob
      [
        blob.filename.to_s,
        blob.download,
        blob.content_type
      ]
    when Hash
      # Hash with :filename and :content keys (or :io for file-like objects)
      content = attachment[:content] || attachment[:io]&.read
      [
        attachment[:filename],
        content,
        attachment[:content_type]
      ]
    else
      # Try to handle file-like objects with read method
      if attachment.respond_to?(:read) && attachment.respond_to?(:original_filename)
        attachment.rewind if attachment.respond_to?(:rewind)
        [
          attachment.original_filename,
          attachment.read,
          attachment.respond_to?(:content_type) ? attachment.content_type : nil
        ]
      else
        nil
      end
    end
  end

  def mime_type_for(filename)
    extension = File.extname(filename).downcase
    MIME_TYPES[extension] || "application/octet-stream"
  end

  def record_contacts(to:, cc:, bcc:)
    all_recipients = Array(to) + Array(cc).compact + Array(bcc).compact

    all_recipients.each do |recipient|
      email, name = parse_email_address(recipient)
      next if email.blank?

      @account.record_contact(email, name)
    end
  end

  # "Ann Lee <ann@example.com>" is ["ann@example.com", "Ann Lee"], "ann@example.com" is ["ann@example.com", nil]
  def parse_email_address(address)
    parsed = Mail::Address.new(address.to_s.strip)
    [ parsed.address, parsed.display_name ]
  rescue Mail::Field::ParseError
    [ nil, nil ]
  end

  def save_sent_email(mail, subject:, body:, body_html:, attachments:, inline_images:, in_reply_to:, references:, sent_copy: nil, **)
    email = sent_copy || @account.messages.new
    email.update!(
      message_id: mail.message_id,
      in_reply_to: in_reply_to,
      references: references,
      folder: "Sent",
      subject: subject,
      from_address: @account.email_address,
      from_name: @account.display_name,
      # Addresses without names, like the mail that syncs in
      to_addresses: Array(mail.to).to_json,
      cc_addresses: Array(mail.cc).to_json,
      body_plain: body,
      body_html: body_html,
      read: true,
      has_attachments: Array(attachments).any?,
      sent_at: Time.current,
      # A quote is part of the text by now
      quoted_message: nil,
      quote_html: nil,
      sending: false
    )

    # A copy that was there already has its attachments
    save_attachments(email, attachments) if attachments.present? && !sent_copy
    # The copy shows its quote's pictures too
    Array(inline_images).each do |image|
      email.attachments.create!(image.slice(:filename, :content_type, :content_id).merge(file_size: image[:content].bytesize))
        .file.attach(io: StringIO.new(image[:content]), filename: image[:filename], content_type: image[:content_type])
    end

    email
  end

  def save_attachments(email, attachments)
    Array(attachments).each do |attachment|
      filename, content, content_type = extract_attachment_data(attachment)
      next unless filename && content

      email_attachment = email.attachments.create!(
        filename: filename,
        content_type: content_type || mime_type_for(filename),
        file_size: content.bytesize
      )

      email_attachment.file.attach(
        io: StringIO.new(content),
        filename: filename,
        content_type: content_type || mime_type_for(filename)
      )
    end
  end
end
