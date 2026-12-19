require "rails_helper"

RSpec.describe Async::Helpers do
  describe ".with_semaphore" do
    it "calls the block once per item and flattens the results" do
      result = described_class.with_semaphore(concurrency: 2, items: [ 1, 2, 3 ]) { |n| [ n, n * 2 ] }

      expect(result).to contain_exactly(1, 2, 2, 4, 3, 6)
    end

    it "passes each item through to the block" do
      seen = []

      described_class.with_semaphore(concurrency: 2, items: [ 1, 2, 3 ]) { |n| seen << n }

      expect(seen).to contain_exactly(1, 2, 3)
    end

    it "returns an empty array when items is empty" do
      expect(described_class.with_semaphore(concurrency: 2, items: []) { |n| n }).to eq([])
    end

    it "defaults to a concurrency of 5 and an empty items list" do
      expect(described_class.with_semaphore { |n| n }).to eq([])
    end

    it "keeps non-array block results unflattened" do
      result = described_class.with_semaphore(concurrency: 2, items: [ 1, 2, 3 ]) { |n| n }

      expect(result).to contain_exactly(1, 2, 3)
    end
  end

  describe ".with_semaphore when a task raises (GH #184)" do
    # The first item raises; the second waits on a condition nobody signals, so it can only end by being stopped.
    def run_with_stuck_sibling(stopped)
      never = Async::Condition.new
      described_class.with_semaphore(concurrency: 2, items: [ :raise, :wait ]) do |item|
        raise "boom" if item == :raise

        begin
          never.wait
        ensure
          stopped << item
        end
      end
    end

    it "re-raises the error and stops the sibling task that is still waiting" do
      stopped = []

      # The timeout turns a leaked sibling (the reactor would wait for it forever) into a failure instead of a hang.
      expect { Timeout.timeout(5) { run_with_stuck_sibling(stopped) } }.to raise_error(RuntimeError, "boom")

      expect(stopped).to eq([ :wait ])
    end

    it "does the same when called inside a running reactor" do # rubocop:disable RSpec/ExampleLength
      stopped = []
      seen = {}

      Sync do |task|
        seen[:error] = begin
          run_with_stuck_sibling(stopped)
        rescue RuntimeError => e
          e.message
        end
        seen[:stopped] = stopped.dup
        task.children&.each(&:stop) # a leaked sibling must not keep the example's reactor alive
      end

      expect(seen).to eq(error: "boom", stopped: [ :wait ])
    end
  end

  describe ".with_barrier" do
    it "calls the block once per item and waits for all of them to complete" do
      completed = []

      described_class.with_barrier(concurrency: 2, items: [ 1, 2, 3 ]) { |n| completed << n }

      expect(completed).to contain_exactly(1, 2, 3)
    end

    it "does not raise when items is empty" do
      expect { described_class.with_barrier(concurrency: 2, items: []) { |n| n } }.not_to raise_error
    end

    it "defaults to a concurrency of 5 and an empty items list" do
      expect { described_class.with_barrier { |n| n } }.not_to raise_error
    end
  end
end
