require "rails_helper"

RSpec.describe Evaluation::SchemaInference do
  def infer(inputs, **options) = described_class.call(inputs, **options)

  def props(schema, *path)
    path.reduce(schema) { |node, key| key == :items ? node.fetch("items") : node.fetch("properties").fetch(key) }
  end

  def deep_sorted?(node)
    case node
    when Hash then node.keys == node.keys.sort && node.values.all? { |v| deep_sorted?(v) }
    when Array then node.all? { |v| deep_sorted?(v) }
    else true
    end
  end

  def passes?(schema, input)
    Orchestration::SchemaValidator.new(schema).validate!(input)
    true
  rescue Orchestration::SchemaValidator::Error
    false
  end

  it "raises ArgumentError for empty input" do
    expect { infer([]) }.to raise_error(ArgumentError)
  end

  it "describes an object with a single type per property as a plain string type" do
    schema = infer([ { "subject" => "a", "count" => 1, "ok" => true } ])

    expect(schema["type"]).to eq("object")
    expect(%w[subject count ok].map { |key| props(schema, key)["type"] }).to eq(%w[string integer boolean])
  end

  it "merges integer and float into number" do
    schema = infer([ { "n" => 1 }, { "n" => 2.5 } ])

    expect(props(schema, "n")["type"]).to eq("number")
  end

  it "keeps a float-only property as number" do
    expect(props(infer([ { "n" => 2.5 } ]), "n")["type"]).to eq("number")
  end

  it "types nil as null and unions it with other seen types, sorted" do
    schema = infer([ { "a" => nil, "b" => nil, "c" => 1 }, { "a" => "x", "b" => nil, "c" => "y" } ])

    expect(props(schema, "a")["type"]).to eq(%w[null string])
    expect(props(schema, "b")["type"]).to eq("null")
    expect(props(schema, "c")["type"]).to eq(%w[integer string])
  end

  describe "required" do
    it "lists the keys present in every object" do
      schema = infer([ { "id" => "1", "note" => "a" }, { "id" => "2" } ])

      expect(schema["required"]).to eq([ "id" ])
    end

    it "does not require a key that is missing from some object" do
      schema = infer([ { "id" => "1", "x" => nil }, { "id" => "2" } ])

      expect(schema.fetch("required", [])).not_to include("x")
    end

    it "computes required per object path inside arrays" do
      schema = infer([ { "emails" => [ { "id" => "1", "subject" => "s" }, { "id" => "2" } ] },
                       { "emails" => [ { "id" => "3", "subject" => "t" } ] } ])

      expect(props(schema, "emails", :items)["required"]).to eq([ "id" ])
      expect(schema["required"]).to eq([ "emails" ])
    end

    it "counts only objects that exist at the path (nested object absent in some inputs)" do
      schema = infer([ { "meta" => { "a" => 1 } }, { "other" => 1 } ])

      expect(props(schema, "meta")["required"]).to eq([ "a" ])
      expect(schema.fetch("required", [])).not_to include("meta")
    end
  end

  describe "enum" do
    it "turns a repeated string with few distinct values into a sorted enum" do
      schema = infer([ { "k" => "b" }, { "k" => "a" }, { "k" => "b" }, { "k" => "a" } ])

      expect(props(schema, "k")).to eq({ "type" => "string", "enum" => %w[a b] })
    end

    it "does not enum a value seen fewer than min_repeats times" do
      schema = infer([ { "k" => "a" }, { "k" => "a" }, { "k" => "a" }, { "k" => "b" } ])

      expect(props(schema, "k")).not_to have_key("enum")
    end

    it "enums at exactly count == 2 * distinct" do
      schema = infer([ { "k" => "a" }, { "k" => "a" }, { "k" => "b" }, { "k" => "b" } ])

      expect(props(schema, "k")["enum"]).to eq(%w[a b])
    end

    it "does not enum above max_enum distinct values" do
      inputs = (1..6).flat_map { |i| [ { "k" => "v#{i}" }, { "k" => "v#{i}" } ] }

      expect(props(infer(inputs), "k")).not_to have_key("enum")
      expect(props(infer(inputs, max_enum: 6), "k")["enum"].size).to eq(6)
    end

    it "honours min_repeats" do
      inputs = [ { "k" => "a" }, { "k" => "a" }, { "k" => "a" } ]

      expect(props(infer(inputs), "k")["enum"]).to eq(%w[a])
      expect(props(infer(inputs, min_repeats: 4), "k")).not_to have_key("enum")
    end

    it "applies to strings inside array items across all inputs" do
      inputs = [ { "tags" => %w[x y] }, { "tags" => %w[x y x] } ]

      expect(props(infer(inputs), "tags", :items)["enum"]).to eq(%w[x y])
    end

    it "never makes numbers or booleans an enum" do
      inputs = [ { "n" => 1, "b" => true }, { "n" => 1, "b" => true }, { "n" => 1, "b" => true }, { "n" => 1, "b" => true } ]

      schema = infer(inputs)
      expect(props(schema, "n")).not_to have_key("enum")
      expect(props(schema, "b")).not_to have_key("enum")
    end
  end

  describe "arrays" do
    it "merges item types across all arrays and inputs" do
      schema = infer([ { "xs" => [ 1, 2 ] }, { "xs" => [ 2.5 ] } ])

      expect(props(schema, "xs")).to include("type" => "array", "items" => hash_including("type" => "number"))
    end

    it "omits items for an always-empty array" do
      schema = infer([ { "xs" => [] }, { "xs" => [] } ])

      expect(props(schema, "xs")).to eq({ "type" => "array" })
    end

    it "infers items from a non-empty array when another is empty" do
      schema = infer([ { "xs" => [] }, { "xs" => [ "a" ] } ])

      expect(props(schema, "xs")["items"]["type"]).to eq("string")
    end
  end

  it "never sets additionalProperties" do
    schema = infer([ { "a" => { "b" => [ { "c" => 1 } ] } } ])

    expect(schema.to_json).not_to include("additionalProperties")
  end

  it "returns string keys, sorted at every depth, regardless of input key order" do
    first = infer([ { "z" => 1, "a" => { "y" => 1, "b" => 2 } } ])
    second = infer([ { "a" => { "b" => 2, "y" => 1 }, "z" => 1 } ])

    expect(first).to eq(second)
    expect(first.to_json).to eq(second.to_json)
    expect(deep_sorted?(first)).to be(true)
  end

  it "accepts symbol-keyed hashes the same as string-keyed ones" do
    expect(infer([ { subject: "s" } ])).to eq(infer([ { "subject" => "s" } ]))
  end

  it "does not mutate its input" do
    inputs = [ { "a" => [ { "b" => "x" } ] } ]

    expect { infer(inputs) }.not_to(change { inputs.to_json })
  end

  it "produces a schema every input passes" do
    inputs = [
      { "emails" => [ { "id" => "1", "subject" => "A", "flag" => nil } ], "n" => 1, "mode" => "x" },
      { "emails" => [], "n" => 2.5, "mode" => "x", "extra" => { "deep" => [ 1, "a" ] } },
      { "emails" => [ { "id" => 2, "subject" => "B" }, { "id" => "3" } ], "n" => 3, "mode" => "y" },
      { "emails" => [ { "id" => "4", "subject" => "C", "flag" => true } ], "n" => 4, "mode" => "y" }
    ]

    schema = infer(inputs)

    expect(inputs.map { |input| passes?(schema, input) }).to all(be(true))
  end

  it "produces a schema that rejects an input missing a required key" do
    schema = infer([ { "id" => "1" }, { "id" => "2" } ])

    expect(passes?(schema, {})).to be(false)
  end
end
