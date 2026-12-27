# frozen_string_literal: true

module ChatsHelper
  # A message reads as a continuation of the one above it when the same person
  # sent it on the same day, shortly after: no avatar, no name, just the line.
  def chat_continuation?(previous, message)
    message.continues?(previous)
  end

  # Differs when a message is drawn differently than before: what an open chat that
  # was cut off goes by (chat_controller.js#showCaughtUp). Not its reactions, which
  # are a part of their own.
  def chat_message_version(message, is_continuation)
    quoted = message.reply_to
    [ message.edited_at&.utc&.iso8601(6), quoted&.id, quoted&.edited_at&.utc&.iso8601(6), ("continues" if is_continuation) ].join("|")
  end
end
