require "rails_helper"

# Assumed API: DatasetExportGuard.call(inputs:, production_inputs:) -> Array of violation messages (empty means clean).
# inputs: the dataset's sample inputs; production_inputs: every input of the agent's runs (Orchestration::AgentRunsQuery).
RSpec.describe Evaluation::DatasetExportGuard do
  let(:production_text) { "Dear Maria Schmidt, your interview at Acme Corp is confirmed for Monday" }
  let(:production_inputs) { [ { "emails" => [ { "id" => "m9", "body" => production_text } ] } ] }

  def violations(*inputs, production: production_inputs)
    described_class.call(inputs: inputs, production_inputs: production)
  end

  it "passes clean synthetic inputs" do
    expect(violations({ "emails" => [ { "id" => "m1", "subject" => "A fresh invented subject line" } ] })).to eq([])
  end

  describe "verbatim production text" do
    it "flags a string leaf that is a production string" do
      expect(violations({ "body" => production_text }).size).to eq(1)
    end

    it "flags a leaf that is a substring of a production string" do
      expect(violations({ "note" => "your interview at Acme Corp is confirmed" }).size).to eq(1)
    end

    it "ignores case and whitespace differences" do
      expect(violations({ "note" => "YOUR   interview\nat Acme   CORP is confirmed" }).size).to eq(1)
    end

    it "flags a leaf nested at any depth, in hashes and arrays" do
      expect(violations({ "a" => [ { "b" => { "c" => [ "your interview at Acme Corp is confirmed" ] } } ] }).size).to eq(1)
    end

    it "finds the production string at any depth of the production input" do
      deep = [ { "x" => [ { "y" => "A very specific confidential sentence here" } ] } ]

      expect(violations({ "t" => "a very specific confidential sentence here" }, production: deep).size).to eq(1)
    end

    it "passes a 19 character copy" do
      copy = production_text[7, 19]

      expect(copy.squish.length).to eq(19)
      expect(violations({ "note" => copy })).to eq([])
    end

    it "flags a 20 character copy" do
      copy = production_text[6, 20]

      expect(copy.squish.length).to eq(20)
      expect(violations({ "note" => copy }).size).to eq(1)
    end

    it "does not flag the same text when there are no production inputs" do
      expect(violations({ "body" => production_text }, production: [])).to eq([])
    end

    it "reports one violation per offending input" do
      expect(violations({ "body" => production_text }, { "ok" => "something else entirely, invented" }, { "body" => production_text }).size).to eq(2)
    end

    it "never echoes production text in its messages" do
      messages = violations({ "body" => production_text, "note" => "your interview at Acme Corp is confirmed" })

      expect(messages).not_to be_empty
      expect(messages.join).not_to include("Maria", "Schmidt", "Acme Corp", "interview")
    end
  end

  describe "local database ids" do
    it "flags an Integer id" do
      expect(violations({ "id" => 42 }).size).to eq(1)
    end

    it "flags an all-digit string id" do
      expect(violations({ "id" => "42" }).size).to eq(1)
    end

    it "flags keys ending in _id and _ids" do
      expect(violations({ "email_id" => 7 }, { "email_ids" => [ 1, "2" ] }).size).to eq(2)
    end

    it "flags ids at any depth, also inside arrays" do
      expect(violations({ "emails" => [ { "meta" => { "thread_id" => "99" } } ] }).size).to eq(1)
    end

    it "passes a non-numeric string id such as a message handle" do
      expect(violations({ "emails" => [ { "id" => "m1" } ], "thread_id" => "t-1" })).to eq([])
    end

    it "passes numbers under keys that are not ids" do
      expect(violations({ "count" => 3, "identity" => 5, "valid" => 1 })).to eq([])
    end

    it "passes an _ids array of non-numeric strings" do
      expect(violations({ "email_ids" => [ "a", "b" ] })).to eq([])
    end

    it "does not echo the id value in its message" do
      expect(violations({ "id" => 424_242 }).join).not_to include("424242")
    end
  end

  describe "the substring rule in both directions" do
    let(:short_production) { [ { "note" => "short text here" } ] }

    it "flags a leaf that wraps a production string of 20+ characters with words added" do
      wrapped = "FYI #{production_text}, see you there"

      expect(violations({ "note" => wrapped }).size).to eq(1)
    end

    it "does not flag a leaf that merely contains a short production string" do
      expect(violations({ "note" => "a long invented sentence that mentions short text here somewhere" }, production: short_production))
        .to eq([])
    end

    it "does not flag a short leaf that is a piece of a long production string" do
      expect(violations({ "note" => "Acme Corp" })).to eq([])
    end

    it "ignores production numbers, nils and booleans" do
      mixed = [ { "n" => 5, "flag" => true, "none" => nil, "list" => [ 1, 2 ] } ]

      expect(violations({ "body" => "an entirely invented sentence of text" }, production: mixed)).to eq([])
    end

    it "does not match text only present as a production hash key" do
      keyed = [ { "a production key that is long enough" => "x" } ]

      expect(violations({ "body" => "a production key that is long enough" }, production: keyed)).to eq([])
    end
  end

  describe "id key matching edge cases" do
    it "passes keys that merely end in id without an underscore" do
      expect(violations({ "paid" => 5, "android" => "12", "grid" => 3, "ids" => 4 })).to eq([])
    end

    it "passes a non-id key whose value is a digit string" do
      expect(violations({ "zip" => "12345", "phone" => 5551234 })).to eq([])
    end

    it "flags an id inside an array of hashes inside a hash, naming the path" do
      expect(violations({ "emails" => [ { "ok" => 1 }, { "thread_id" => 8 } ] }))
        .to eq([ "input 1: local database id at emails[1].thread_id" ])
    end

    it "flags an id under a key reached through a nested array" do
      expect(violations({ "groups" => [ [ { "id" => 3 } ] ] }).size).to eq(1)
    end

    it "flags an _ids array of integers and digit strings, but not an empty one" do
      expect(violations({ "email_ids" => [ 1, "2" ] }).size).to eq(1)
      expect(violations({ "email_ids" => [] })).to eq([])
    end

    it "flags camelCase and any-case id keys and a bare _id" do
      expect(violations({ "userId" => 1 }, { "user_ID" => 2 }, { "UserIds" => [ 3 ] }, { "_id" => 4 }, { "ID" => 5 }, { "userIDs" => [ 6 ] }).size).to eq(6)
    end

    it "flags an array of arrays of ids" do
      expect(violations({ "email_ids" => [ [ 1, 2 ] ] }).size).to eq(1)
    end

    it "passes camel-looking keys that are not ids" do
      expect(violations({ "Paid" => 5, "Android" => 1, "valid" => 2 })).to eq([])
    end

    it "passes an _ids array mixing ids with handles" do
      expect(violations({ "email_ids" => [ 1, "m2" ] })).to eq([])
    end

    it "passes values that are not whole numbers" do
      expect(violations({ "id" => 1.5 }, { "id" => "12a" }, { "id" => nil }, { "id" => "" })).to eq([])
    end

    it "keeps scanning inside a hash held by an id key" do
      expect(violations({ "id" => { "user_id" => 4 } })).to eq([ "input 1: local database id at id.user_id" ])
    end

    it "stringifies symbol keys" do
      expect(violations({ id: 4 }).size).to eq(1)
    end
  end

  it "accumulates every violation across inputs" do
    expect(violations({ "id" => 1, "body" => production_text }, { "email_ids" => [ 3 ] }).size).to be >= 3
  end
end
