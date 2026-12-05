source "https://rubygems.org"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.3"
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem "propshaft"
# Use SQLite as the database for Active Record
gem "sqlite3"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Use JavaScript with ESM import maps [https://github.com/rails/importmap-rails]
gem "importmap-rails"
# Hotwire's SPA-like page accelerator [https://turbo.hotwired.dev]
gem "turbo-rails"
# Hotwire's modest JavaScript framework [https://stimulus.hotwired.dev]
gem "stimulus-rails"
# Tailwind CSS [https://github.com/rails/tailwindcss-rails]
gem "tailwindcss-rails", "~> 4.0"
# Build JSON APIs with ease [https://github.com/rails/jbuilder]
gem "jbuilder"

# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
gem "bcrypt", "~> 3.1.22"

# For parsing email messages (IMAP/SMTP)
gem "mail"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Use the database-backed adapters for Rails.cache, Active Job, and Action Cable
gem "solid_cache"
gem "solid_queue"
gem "solid_cable"

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# Deploy this application anywhere as a Docker container [https://kamal-deploy.org]
gem "kamal", require: false

# Add HTTP asset caching/compression and X-Sendfile acceleration to Puma [https://github.com/basecamp/thruster/]
gem "thruster", require: false

# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
gem "image_processing", "~> 2.0"
# image_processing 2.0 made ruby-vips a soft dependency; we use the vips
# variant_processor (Rails 8 default) for avatar resizing.
gem "ruby-vips"

# Create zip files for folder downloads
gem "rubyzip", "~> 3.5"

# Markdown, for previewing .md files in the Files tool
gem "commonmarker", "~> 3.0"

# Reads a csv file's rows, for showing it as a table (FilePreview)
gem "csv", "~> 3.3", require: false

# Syntax highlighting, for previewing code files in the Files tool
gem "rouge", "~> 5.1"

# iCalendar parsing and generation
gem "icalendar"

# Recurrence rule handling
gem "ice_cube"

# HTTP client for CalDAV
gem "faraday"

# Error reporting, off unless SENTRY_DSN is set. Works with any Sentry-compatible
# collector, self-hosted ones included (Bugsink, GlitchTip, Sentry itself).
gem "sentry-ruby"
gem "sentry-rails"

# LiveKit video conferencing token generation
gem "livekit-server-sdk", "~> 1.0", require: "livekit"

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem "bundler-audit", require: false

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false
end

group :development do
  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem "web-console"

  # Preview emails in the browser instead of sending them
  gem "letter_opener"
end

group :test do
  # Use system testing [https://guides.rubyonrails.org/testing.html#system-testing]
  gem "capybara"
  gem "selenium-webdriver"

  # Mock HTTP requests for CalDAV testing
  gem "webmock"
end

gem "noticed", "~> 3.0"

# TOTP two-factor authentication
gem "rotp", "~> 6.3"
gem "rqrcode", "~> 3.0"

# ALTCHA proof-of-work spam protection
gem "altcha"

# Model Context Protocol server for Claude and the dobase CLI [https://github.com/modelcontextprotocol/ruby-sdk]
gem "mcp", "~> 1.8"

gem "web-push", "~> 3.0.1"
