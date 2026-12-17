# frozen_string_literal: true

# Turbo::StreamsChannel asks whether its listener may open the chat (TurboStreamsAccess).
# The channel is the gem's and loaded once; the module is the app's and a new one after
# every reload in development, so it is looked for by name: a change to it needs a restart.
Rails.application.config.to_prepare do
  unless Turbo::StreamsChannel.ancestors.any? { |ancestor| ancestor.name == "TurboStreamsAccess" }
    Turbo::StreamsChannel.include(TurboStreamsAccess)
  end
end
