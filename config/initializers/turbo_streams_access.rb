# frozen_string_literal: true

# Turbo::StreamsChannel asks whether its listener may open the chat (TurboStreamsAccess).
# On every reload in development, since the channel is reloaded along with the app.
Rails.application.config.to_prepare do
  Turbo::StreamsChannel.include(TurboStreamsAccess) unless Turbo::StreamsChannel < TurboStreamsAccess
end
