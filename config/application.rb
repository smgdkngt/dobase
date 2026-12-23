require_relative "boot"

require "rails/all"
require_relative "../lib/middleware/without_client_ip"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Dobase
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets middleware puma tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Autoload app/services directory
    config.autoload_paths << Rails.root.join("app/services")

    # Links to uploads (attachments, images, avatars) stop working after a day, so a link
    # kept by someone who has since lost access to a tool, or fetched with an access token
    # that was revoked, stops working too. Pages generate fresh links whenever they render.
    config.active_storage.urls_expire_in = 1.day

    # Tries again when the mail server can't be reached
    config.action_mailer.delivery_job = "MailDeliveryJob"

    config.middleware.insert_before ActionDispatch::RemoteIp, WithoutClientIp

    config.i18n.available_locales = %i[en nl de fr es pt it fa ar he tr pl uk cs ro sv da nb fi ja ko zh id hi]
    config.i18n.default_locale = :en
    config.i18n.load_path += Dir[Rails.root.join("config/locales/**/*.{rb,yml}")]
  end
end
