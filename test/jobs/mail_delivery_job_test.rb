# frozen_string_literal: true

require "test_helper"

class MailDeliveryJobTest < ActiveJob::TestCase
  include ActionMailer::TestHelper

  # A mail server that answers with an error the first so many times
  class Failing
    class << self
      attr_accessor :error, :times, :tried
    end

    def initialize(_settings) = nil

    def deliver!(mail)
      self.class.tried += 1
      raise self.class.error if self.class.tried <= self.class.times

      ActionMailer::Base.deliveries << mail
    end
  end

  setup do
    ActionMailer::Base.add_delivery_method :failing, Failing
    @delivery_method = PasswordsMailer.delivery_method
    PasswordsMailer.delivery_method = :failing
    ActionMailer::Base.deliveries.clear
  end

  teardown { PasswordsMailer.delivery_method = @delivery_method }

  test "every mailer sends through it" do
    assert_enqueued_with(job: MailDeliveryJob) { PasswordsMailer.reset(users(:one)).deliver_later }
  end

  test "mail is sent once the mail server's name can be looked up again" do
    failing(SocketError.new("getaddrinfo: Temporary failure in name resolution"), times: 2)

    perform_enqueued_jobs { PasswordsMailer.reset(users(:one)).deliver_later }

    assert_equal 3, Failing.tried
    assert_equal 1, ActionMailer::Base.deliveries.size
  end

  test "a mail server that is busy is tried again" do
    failing(Net::SMTPServerBusy.new("421 Try again later"), times: 1)

    perform_enqueued_jobs { PasswordsMailer.reset(users(:one)).deliver_later }

    assert_equal 1, ActionMailer::Base.deliveries.size
  end

  test "a mail server that stays away makes the job fail, so that it is reported" do
    failing(Errno::ECONNREFUSED.new, times: 100)

    assert_job_fails_with(Errno::ECONNREFUSED) { PasswordsMailer.reset(users(:one)).deliver_later }
    assert_equal 8, Failing.tried
  end

  test "refused mail is not tried again, and the job fails" do
    failing(Net::SMTPFatalError.new("550 No such user"), times: 100)

    assert_job_fails_with(Net::SMTPFatalError) { PasswordsMailer.reset(users(:one)).deliver_later }
    assert_equal 1, Failing.tried
  end

  test "mail about something that is gone by then is dropped" do
    failing(nil, times: 0)
    user = User.create!(first_name: "Gone", last_name: "Soon", email_address: "gone@example.com", password: "a-long-password-1")
    PasswordsMailer.reset(user).deliver_later
    user.destroy!

    perform_enqueued_jobs

    assert_equal 0, Failing.tried
  end

  test "mail that may have gone out already is not sent again" do
    failing(Net::ReadTimeout.new, times: 100)

    assert_job_fails_with(Net::ReadTimeout) { PasswordsMailer.reset(users(:one)).deliver_later }
    assert_equal 1, Failing.tried
  end

  private

  # perform_enqueued_jobs wraps what a job raises
  def assert_job_fails_with(error, &)
    raised = assert_raises(Minitest::UnexpectedError) { perform_enqueued_jobs(&) }
    assert_kind_of error, raised.error
  end

  def failing(error, times:)
    Failing.error = error
    Failing.times = times
    Failing.tried = 0
  end
end
