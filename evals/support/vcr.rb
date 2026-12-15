require "vcr"

module Evals
  module Support
    # Eval cassettes live in evals/cassettes, apart from spec/cassettes.
    VCR.configure do |config|
      config.cassette_persisters[:evals] = Object.new.extend(VCR::Cassette::Persisters::FileSystem).tap do |persister|
        persister.storage_location = Rails.root.join("evals/cassettes").to_s
      end
    end

    # Pass as VCR cassette options: VCR.use_cassette(name, **Evals::Support::CASSETTE_OPTIONS)
    CASSETTE_OPTIONS = { persist_with: :evals, record: :once, match_requests_on: %i[method uri body] }.freeze
  end
end
