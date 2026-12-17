require "rails_helper"
require_relative "captures"

RSpec.describe Evals::Support::Captures do
  it "returns the block's value and the payloads fired inside it only" do
    ActiveSupport::Notifications.instrument("demo.captures", n: 0)
    value, payloads = described_class.events("demo.captures") do
      ActiveSupport::Notifications.instrument("demo.captures", n: 1)
      ActiveSupport::Notifications.instrument("other.captures", n: 2)
      :done
    end
    ActiveSupport::Notifications.instrument("demo.captures", n: 3)

    expect([ value, payloads.pluck(:n) ]).to eq([ :done, [ 1 ] ])
  end
end
