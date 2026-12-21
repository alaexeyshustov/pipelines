# The :test queue adapter keeps enqueued jobs across examples; only job, mailer and a few other spec types include
# ActiveJob::TestHelper, which clears them. Clear them for every example, so `have_been_enqueued` in a service, lib or
# bin spec sees only its own jobs.
RSpec.configure do |config|
  config.before do
    adapter = ActiveJob::Base.queue_adapter
    next unless adapter.respond_to?(:enqueued_jobs)

    adapter.enqueued_jobs.clear
    adapter.performed_jobs.clear
  end
end
