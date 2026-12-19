require "rails_helper"

RSpec.describe "config/recurring.yml" do # rubocop:disable RSpec/DescribeClass
  let(:config) { YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true) }
  let(:entry) { config.fetch("production").values.find { |task| task["class"] == "Orchestration::FailAbandonedRunsJob" } }

  describe "the abandoned runs sweep (GH #184)" do
    it "is scheduled in production" do
      expect(entry).to be_present
    end

    it "names a job class that exists, on the default queue" do
      expect(entry).to include("queue" => "default")
      expect(entry.fetch("class").constantize).to be < ApplicationJob
    end

    it "runs every 15 minutes" do
      cron = Fugit.parse(entry.fetch("schedule"))
      first = cron.next_time(Time.utc(2026, 1, 1, 0, 3))

      expect(cron.next_time(first.to_t).to_t - first.to_t).to eq(15.minutes)
    end

    it "has a description" do
      expect(entry["description"]).to be_present
    end

    it "is not scheduled in development, like every other recurring job" do
      expect(config.except("production").values.flat_map(&:values).pluck("class")).not_to include("Orchestration::FailAbandonedRunsJob")
    end
  end
end
