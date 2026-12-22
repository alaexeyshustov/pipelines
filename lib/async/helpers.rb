module Async
  module Helpers
    # OpenTelemetry keeps its context in a Fiber ivar that Async children don't inherit (GH #269, ADR 0022), so the
    # caller's context is captured before the reactor starts and attached in every child.
    def self.with_semaphore(concurrency: 5, items: [])
      context = OpenTelemetry::Context.current
      Sync do
        semaphore = Async::Semaphore.new(concurrency)
        tasks = items.map { |item| semaphore.async { OpenTelemetry::Context.with_current(context) { yield(item) } } }
        tasks.flat_map(&:wait)
      ensure
        tasks&.each(&:stop)
      end
    end

    def self.with_barrier(concurrency: 5, items: [])
      context = OpenTelemetry::Context.current
      Sync do
        barrier = Async::Barrier.new
        semaphore = Async::Semaphore.new(concurrency, parent: barrier)

        items.each do |item|
          semaphore.async { OpenTelemetry::Context.with_current(context) { yield(item) } }
        end

        barrier.wait
      end
    end
  end
end
