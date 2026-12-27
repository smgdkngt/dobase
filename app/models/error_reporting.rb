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
  # (Referer), what the error says, and what happened until then.
  def self.scrub(event)
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    if (request = event.request)
      request.data = filter.filter(request.data) if request.data.is_a?(Hash)
      request.url = without_secret_links(request.url)
      request.headers = without_secret_links(request.headers)
    end

    event.transaction = without_secret_links(event.transaction)
    event.message = without_secret_links(event.message)
    event.extra = without_secret_links(event.extra)
    event.contexts = without_secret_links(event.contexts)
    event.exception&.values&.each { |error| error.value = without_secret_links(error.value) }
    event.breadcrumbs&.each do |breadcrumb|
      breadcrumb.message = without_secret_links(breadcrumb.message)
      breadcrumb.data = without_secret_links(breadcrumb.data)
    end
    event
  end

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
