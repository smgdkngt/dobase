# frozen_string_literal: true

module Calendars
  # What went wrong syncing with a calendar server, in words someone who set up the account can
  # act on, read off the message the sync kept (`sync_error`), as Mails::ConnectionProblem does.
  module ConnectionProblem
    module_function

    # A sentence that starts in lower case and ends with a full stop, to follow "Not updated since 9:41: "
    def in_words(message)
      message = message.to_s.squish.sub(/\A((Connection failed|Unexpected error): )+/, "")
      case message
      when Calendars::Account::AUTHENTICATION_FAILED
        Translation.translate("the calendar server didn't accept the username or password.")
      when /could not be (found|looked up)|getaddrinfo|name or service not known|nodename nor servname/i
        Translation.translate("the server could not be found. Check the CalDAV URL.")
      when /a local address|a private network/ then Mails::ConnectionProblem.lowercase_first(message)
      when /execution expired|timed out|timeout|ETIMEDOUT/i
        Translation.translate("the calendar server didn't answer in time.")
      when /connection refused|ECONNREFUSED|unreachable|EHOSTUNREACH|ENETUNREACH|connection reset|end of file|ECONNRESET/i
        Translation.translate("the calendar server couldn't be reached. Check the CalDAV URL, or try again later.")
      when /SSL|certificate|wrong version number/i
        Translation.translate("no secure connection to the calendar server could be made.")
      when "" then Translation.translate("something went wrong syncing.")
      else Translation.translate("the calendar couldn't be synced (%{error}).", error: message.truncate(200).delete_suffix("."))
      end
    end
  end
end
