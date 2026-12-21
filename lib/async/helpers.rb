module Async
  module Helpers
    def self.with_semaphore(concurrency: 5, items: [])
      Sync do
        semaphore = Async::Semaphore.new(concurrency)
        tasks = items.map { |item| semaphore.async { yield(item) } }
        tasks.flat_map(&:wait)
      ensure
        tasks&.each(&:stop)
      end
    end

    def self.with_barrier(concurrency: 5, items: [])
      Sync do
        barrier = Async::Barrier.new
        semaphore = Async::Semaphore.new(concurrency, parent: barrier)

        items.each do |item|
          semaphore.async { yield(item) }
        end

        barrier.wait
      end
    end
  end
end
