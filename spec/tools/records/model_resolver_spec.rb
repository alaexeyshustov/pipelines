require "rails_helper"

RSpec.describe Records::ModelResolver do
  let(:resolver) do
    stub_const("ResolverHost", Class.new { include Records::ModelResolver })
    ResolverHost.new
  end

  describe "#resolve_model" do
    it "resolves the interviews table to the Interview model" do
      expect(resolver.resolve_model("interviews")).to eq(Interview)
    end

    it "accepts a symbol" do
      expect(resolver.resolve_model(:interviews)).to eq(Interview)
    end

    it "raises ModelNotFound naming the table and the supported one" do
      expect { resolver.resolve_model("users") }
        .to raise_error(Records::ModelNotFound, "Unknown table 'users'. Use: interviews.")
    end

    it "raises ModelNotFound for nil" do
      expect { resolver.resolve_model(nil) }.to raise_error(Records::ModelNotFound, "Unknown table ''. Use: interviews.")
    end
  end

  it "defines ModelNotFound as an ArgumentError" do
    expect(Records::ModelNotFound.superclass).to eq(ArgumentError)
  end
end
