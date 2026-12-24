# frozen_string_literal: true

# Sends the mail the app itself writes: invitations, digests, a forgotten password. Mail
# written in the mail tool goes through SendMailJob, over the account's own server.
#
# A mail server that can't be reached, hangs up or says it is busy is tried again for a bit
# over an hour. Now and then it had taken the mail already, and someone gets it twice, which
# is better than not at all. A server that is only slow to answer has likely taken it, so
# that isn't tried again. Whatever still goes wrong makes the job fail, which is reported.
class MailDeliveryJob < ActionMailer::MailDeliveryJob
  retry_on(*SmtpSendService::UNREACHABLE, Errno::ECONNRESET, EOFError, Net::SMTPServerBusy,
           wait: :polynomially_longer, attempts: 8)
  # What it was about is gone, such as an invitation taken back in the meantime
  discard_on ActiveJob::DeserializationError
end
