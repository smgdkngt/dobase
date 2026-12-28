require "active_support/core_ext/integer/time"

Rails.application.configure do
  # The key the Docker entrypoint keeps in the storage volume when no
  # SECRET_KEY_BASE is given (see bin/docker-entrypoint). Read here too, so a
  # `docker exec ... bin/rails console`, which skips the entrypoint, has it.
  key_file = Rails.root.join("storage", "secret_key_base")
  if ENV["SECRET_KEY_BASE"].blank? && key_file.exist?
    config.secret_key_base = key_file.read.strip
  end

  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Turn on fragment caching in view templates.
  config.action_controller.perform_caching = true

  # Cache assets for far-future expiry since they are all digest stamped.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Store uploaded files on the local file system (see config/storage.yml for options).
  config.active_storage.service = :local

  # SSL is enabled unless DISABLE_SSL is set (ONCE sets this automatically on localhost).
  config.assume_ssl = ENV["DISABLE_SSL"].blank?
  config.force_ssl = ENV["DISABLE_SSL"].blank?

  # Log to STDOUT with the current request id as a default log tag.
  config.log_tags = [ :request_id ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)

  # Change to "debug" to log everything (including potentially personally-identifiable information!).
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Replace the default in-process memory cache store with a durable alternative.
  config.cache_store = :solid_cache_store

  # Replace the default in-process and non-durable queuing backend for Active Job.
  config.active_job.queue_adapter = :solid_queue
  config.solid_queue.connects_to = { database: { writing: :queue } }

  # A mail that couldn't be sent is an error, which MailDeliveryJob tries again or reports.
  # An installation without a mail server sends none, and nobody has to hear of each.
  config.action_mailer.raise_delivery_errors = ENV["SMTP_ADDRESS"].present?
  config.x.sends_mail = ENV["SMTP_ADDRESS"].present?

  # Where links in mail go: APP_HOST, or the address ONCE gives an installation
  # (BASE_URL, e.g. "https://dobase.example.com"). Without TLS the links are http.
  base_url = URI.parse(ENV["BASE_URL"]) if ENV["BASE_URL"].present?
  base_host = [ base_url.host, (base_url.port unless base_url.port == base_url.default_port) ].compact.join(":") if base_url
  config.action_mailer.default_url_options = {
    host: ENV["APP_HOST"].presence || base_host || "localhost",
    protocol: base_url&.scheme || (ENV["DISABLE_SSL"].present? ? "http" : "https")
  }

  # Outgoing SMTP server. Set SMTP_* environment variables in your deploy secrets.
  config.action_mailer.delivery_method = :smtp
  config.action_mailer.smtp_settings = {
    user_name: ENV["SMTP_USERNAME"].presence,
    password: ENV["SMTP_PASSWORD"].presence,
    address: ENV.fetch("SMTP_ADDRESS", "localhost"),
    port: ENV.fetch("SMTP_PORT", 587).to_i,
    # A server without a login is not asked for one
    authentication: (:plain if ENV["SMTP_USERNAME"].present?),
    enable_starttls_auto: true
  }

  # A demo instance sends no email at all (see docs/demo.md)
  config.action_mailer.perform_deliveries = false if ENV["DEMO_MODE"] == "true"

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Enable DNS rebinding protection and other `Host` header attacks.
  # config.hosts = [
  #   "example.com",     # Allow requests from example.com
  #   /.*\.example\.com/ # Allow requests from subdomains like `www.example.com`
  # ]
  #
  # Skip DNS rebinding protection for the default health check endpoint.
  # config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end
