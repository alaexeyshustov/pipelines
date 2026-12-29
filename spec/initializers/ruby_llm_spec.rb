require "rails_helper"

RSpec.describe "RubyLLM initializer timeouts" do # rubocop:disable RSpec/DescribeClass
  let(:config) { RubyLLM::Configuration.new }

  def load_initializer(env = {})
    stub_const("ENV", ENV.to_h.except("RUBYLLM_CONNECT_TIMEOUT", "RUBYLLM_REQUEST_TIMEOUT", "RUBYLLM_MAX_RUN_TIME").merge(env))
    allow(RubyLLM).to receive(:configure).and_yield(config)
    load Rails.root.join("config/initializers/ruby_llm.rb").to_s
    config
  end

  it "fails a connection fast, keeps hosted requests at 300 s, and outlasts every retry of one request" do
    expect(load_initializer).to have_attributes(connect_timeout: 10, request_timeout: 300, max_run_time: (300 * 4) + 60)
  end

  it "takes each timeout from ENV" do
    env = { "RUBYLLM_CONNECT_TIMEOUT" => "3", "RUBYLLM_REQUEST_TIMEOUT" => "900", "RUBYLLM_MAX_RUN_TIME" => "4000" }

    expect(load_initializer(env)).to have_attributes(connect_timeout: 3, request_timeout: 900, max_run_time: 4000)
  end

  it "derives max_run_time from a larger request timeout, for a slow local model" do
    expect(load_initializer("RUBYLLM_REQUEST_TIMEOUT" => "900")).to have_attributes(max_run_time: (900 * 4) + 60)
  end

  it "rejects a non-numeric timeout at boot" do
    expect { load_initializer("RUBYLLM_CONNECT_TIMEOUT" => "ten") }.to raise_error(ArgumentError)
  end
end
