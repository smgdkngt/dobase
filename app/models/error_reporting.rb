# frozen_string_literal: true

# Sends errors to a Sentry-compatible collector, and does nothing at all unless
# SENTRY_DSN is set — a self-hoster who doesn't want it never notices it's here.
#
#   SENTRY_DSN     the collector's address (Bugsink, GlitchTip, Sentry, ...)
#   SENTRY_ENV     what to call this installation, defaults to the Rails environment
#   KAMAL_VERSION  set by Kamal; reported as the release, so an error names its deploy
module ErrorReporting
  # Errors Rails answers for by itself: a request for something that isn't there,
  # a request that was never valid. They're answers, not faults.
  ALREADY_HANDLED = %w[
    ActiveRecord::RecordNotFound
    ActionController::RoutingError
    ActionController::BadRequest
    ActionController::ParameterMissing
    ActionController::InvalidAuthenticityToken
    ActionController::UnknownFormat
    ActiveStorage::UnrepresentableError
    ActionDispatch::Http::MimeNegotiation::InvalidType
  ].freeze

  # What these say is a piece of what couldn't be read: a mail's header, an answer
  UNREADABLE = /\A(Mail::Field::.*ParseError|JSON::(Parser|Generator)Error|Net::IMAP::ResponseParseError|NoMatchingPattern(Key)?Error)\z/
  # And these quote what they were given
  QUOTING = /\A(KeyError|ArgumentError|FrozenError|URI::.*Error)\z/
  DATABASE = /\A(ActiveRecord|SQLite3)::/
  # In an address of a page the @ is written %40
  ADDRESS = /[^\s<>"'(),;:|@]{1,64}(?:@|%40)[^\s<>"'(),;:|@]{1,255}/
  # Up to the end when the closing quote is cut off: the gem sends the first 8 KB
  # (and not from the apostrophe in "can't be blank")
  SQL_TEXT = /(?<name>"[^"]*")|(?<![A-Za-z]{2})'(?:[^']|'')*(?:'|\z)/
  # Ruby writes a quote within quotes as \"
  QUOTED = /"(?:\\.|[^"\\])*(?:"|\\?\z)/m
  # The page before, and the page of the tile that asked (workspace_controller.js): both say
  # what was searched for
  PAGES = %w[Referer X-Tile-Address].freeze

  def self.dsn
    ENV["SENTRY_DSN"].presence
  end

  def self.enabled?
    dsn.present?
  end

  def self.configure!
    return unless enabled?

    Sentry.init do |config|
      config.dsn = dsn
      config.environment = ENV["SENTRY_ENV"].presence || Rails.env
      config.release = ENV["KAMAL_VERSION"].presence
      config.breadcrumbs_logger = [ :active_support_logger ]
      config.excluded_exceptions += ALREADY_HANDLED
      # Errors only: no performance traces, and nothing personal beyond who hit it.
      config.traces_sample_rate = 0.0
      config.send_default_pii = false
      config.before_send = ->(event, _hint) { scrub(event) }
    end

    # What the app reports itself with Rails.error.report: a message the sync couldn't save,
    # a mailbox that stopped syncing. sentry-rails only subscribes to those when Sentry is
    # running by the time its own setup runs, which is before this (config/initializers/error_reporting.rb).
    require "sentry/rails/error_subscriber"
    Rails.error.subscribe(Sentry::Rails::ErrorSubscriber.new)
  end

  # Rails already filters passwords and tokens out of its own logs; the same list
  # keeps them out of an error report. An address with a secret in its path
  # (SecretLinks) can be anywhere in one: the page asked for, the page before it
  # (Referer), what the error says, and what happened until then. What was looked for on
  # the page before isn't sent either, nor what an error quotes of someone's mail.
  def self.scrub(event)
    scrub_texts(event)
  rescue StandardError => error
    # Text that can't be gone through isn't sent, and the error is still told: what it was and where
    Rails.logger.warn("An error is reported without its texts: #{error.class}")
    without_texts(event)
  end

  def self.scrub_texts(event)
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    if (request = event.request)
      request.data = filter.filter(request.data) if request.data.is_a?(Hash)
      request.url = without_secret_links(request.url)
      request.headers = without_secret_links(request.headers)
      PAGES.each { |name| request.headers[name] = request.headers[name].sub(/\?.*/m, "") if request.headers&.key?(name) }
    end

    event.transaction = without_secret_links(event.transaction)
    event.message = without_secret_links(event.message)
    event.extra = without_secret_links(event.extra)
    event.contexts = without_addresses(without_secret_links(event.contexts))
    without_quotes(event.exception.values) if event.exception
    event.breadcrumbs&.each do |breadcrumb|
      breadcrumb.message = without_secret_links(breadcrumb.message)
      breadcrumb.data = without_secret_links(breadcrumb.data)
    end
    event
  end

  private_class_method :scrub_texts

  def self.without_texts(event)
    event.breadcrumbs = event.message = event.transaction = nil
    event.request&.instance_variables&.each { |name| event.request.instance_variable_set(name, nil) unless name == :@method }
    event.extra = {}
    event.contexts = {}
    event.exception&.values&.each { |said| said.value = "[text left out]" }
    event
  end
  private_class_method :without_texts

  # What an error and its causes say, without what they quote of a mail. An error around
  # another one (a view's, around what went wrong in it) often says the same again under a
  # name of its own, so what holds for one of them holds for all.
  def self.without_quotes(errors)
    unreadable, quoting, database = [ UNREADABLE, QUOTING, DATABASE ].map { |names| errors.any? { |error| names.match?(error.type.to_s) } }

    errors.each do |error|
      next error.value = "[text left out]" if unreadable

      text = without_secret_links(error.value.to_s)
      text = text.gsub(QUOTED, '"?"') if quoting
      text = text.gsub(SQL_TEXT) { $~[:name] || "'?'" } if database
      error.value = without_addresses(text)
    end
  end
  private_class_method :without_quotes

  # A Message-ID looks like an address and is how a mail is found again
  def self.without_addresses(value)
    case value
    when String then value.gsub(ADDRESS, "[address]")
    when Hash then value.to_h { |key, inner| [ key, key.to_s == "message_id" ? inner : without_addresses(inner) ] }
    when Array then value.map { |inner| without_addresses(inner) }
    else value
    end
  end
  private_class_method :without_addresses

  def self.without_secret_links(value)
    case value
    when String then SecretLinks.filter(value)
    when Hash then value.transform_values { |inner| without_secret_links(inner) }
    when Array then value.map { |inner| without_secret_links(inner) }
    else value
    end
  end
  private_class_method :without_secret_links
end
