require "rails_helper"

RSpec.describe Orchestration::InitialInputCoercer do
  let(:schema) do
    { "type" => "object",
      "required" => %w[providers],
      "properties" => {
        "name"      => { "type" => "string" },
        "providers" => { "type" => "array", "items" => { "type" => "string", "enum" => %w[gmail yahoo] } },
        "tags"      => { "type" => "array", "items" => { "type" => "string" } },
        "status"    => { "type" => "string", "enum" => %w[active inactive] },
        "date_from" => { "type" => "string", "format" => "date" },
        "limit"     => { "type" => "integer" },
        "ratio"     => { "type" => "number" },
        "dry"       => { "type" => "boolean" },
        "topic"     => { "type" => "string", "format" => "hardcoded", "enum" => [ "job applications" ] }
      } }
  end
  let(:coercer) { described_class.new(schema) }

  def coerce(raw) = coercer.coerce(raw)

  describe "#fields" do
    it "lists every property with the kind the UI renders" do
      kinds = coercer.fields.to_h { |field| [ field.name, field.kind ] }

      expect(kinds).to eq("name" => :text, "providers" => :checkboxes, "tags" => :text, "status" => :select,
                          "date_from" => :date, "limit" => :number, "ratio" => :number, "dry" => :boolean,
                          "topic" => :hardcoded)
    end

    it "marks the required fields" do
      required = coercer.fields.select(&:required).map(&:name)

      expect(required).to eq(%w[providers])
    end
  end

  describe "#coerce" do
    it "keeps a string as it is" do
      expect(coerce("name" => "Acme").input).to include("name" => "Acme")
    end

    it "converts an integer" do
      expect(coerce("limit" => "5").input).to include("limit" => 5)
    end

    it "rejects a non-integer for an integer field and names the field" do
      result = coerce("limit" => "5.5")

      expect(result.errors).to contain_exactly(a_string_including("limit"))
    end

    it "converts a number to an Integer when it parses as one, else a Float" do
      expect([ coerce("ratio" => "3").input["ratio"], coerce("ratio" => "2.5").input["ratio"] ]).to eq([ 3, 2.5 ])
    end

    it "rejects a non-numeric number" do
      expect(coerce("ratio" => "abc").errors).to contain_exactly(a_string_including("ratio"))
    end

    it "rejects hexadecimal and infinite numbers" do
      errors = %w[0x1A 1e400 Infinity NaN].map { |raw| coerce("ratio" => raw).errors }

      expect(errors).to all(contain_exactly(a_string_including("ratio")))
    end

    it "accepts decimal and exponent numbers" do
      values = %w[-1.5 .5 1e3].map { |raw| coerce("ratio" => raw).input["ratio"] }

      expect(values).to eq([ -1.5, 0.5, 1000.0 ])
    end

    it "converts true/false/1/0 to booleans" do
      values = %w[true false 1 0].map { |raw| coerce("dry" => raw).input["dry"] }

      expect(values).to eq([ true, false, true, false ])
    end

    it "rejects another boolean word" do
      expect(coerce("dry" => "maybe").errors).to contain_exactly(a_string_including("dry"))
    end

    it "stores an absent boolean as false" do
      expect(coerce({}).input).to include("dry" => false)
    end

    it "accepts a strict YYYY-MM-DD date" do
      expect(coerce("date_from" => "2026-12-01").input).to include("date_from" => "2026-12-01")
    end

    it "rejects a date in another format or a date that does not exist" do
      errors = [ "12/01/2026", "2026-13-01", "2026-02-30" ].map { |raw| coerce("date_from" => raw).errors }

      expect(errors).to all(contain_exactly(a_string_including("date_from")))
    end

    it "accepts a listed string enum value and rejects another" do
      expect(coerce("status" => "active").input).to include("status" => "active")
      expect(coerce("status" => "other").errors).to contain_exactly(a_string_including("status"))
    end

    it "splits a comma separated string for an array of enum" do
      expect(coerce("providers" => "gmail,yahoo").input).to include("providers" => %w[gmail yahoo])
    end

    it "uses an Array as it is" do
      expect(coerce("providers" => %w[gmail]).input).to include("providers" => %w[gmail])
    end

    it "rejects an array item outside the enum" do
      expect(coerce("providers" => "gmail,nope").errors).to contain_exactly(a_string_including("providers"))
    end

    it "splits a comma separated string for an array without items enum" do
      expect(coerce("tags" => "a,b").input).to include("tags" => %w[a b])
    end

    it "casts each array item to its item type" do
      schema["properties"]["ids"] = { "type" => "array", "items" => { "type" => "integer" } }

      expect(coerce("ids" => "1, 2").input).to include("ids" => [ 1, 2 ])
      expect(coerce("ids" => %w[3]).input).to include("ids" => [ 3 ])
    end

    it "rejects an array item that does not cast to its item type" do
      schema["properties"]["ids"] = { "type" => "array", "items" => { "type" => "integer" } }

      expect(coerce("ids" => "1,x").errors).to contain_exactly(a_string_including("ids"))
    end

    it "rejects a non-String array item" do
      expect(coerce("tags" => [ 1, { "a" => 1 } ]).errors).to contain_exactly(a_string_including("tags"))
    end

    it "enforces minItems" do
      schema["properties"]["providers"]["minItems"] = 1

      expect(coerce("providers" => []).errors).to contain_exactly(a_string_including("providers"))
    end

    it "treats an empty string as absent" do
      result = coerce("name" => "", "date_from" => "", "limit" => "")

      expect(result.input).not_to include("name", "date_from", "limit")
      expect(result.errors).to be_empty
    end

    it "refuses an unknown key" do
      expect(coerce("bogus" => "x").errors).to contain_exactly(a_string_including("bogus"))
    end

    it "refuses a hardcoded key" do
      expect(coerce("topic" => "x").errors).to contain_exactly(a_string_including("topic"))
    end

    it "refuses a value that is neither a String nor an Array" do
      expect(coerce("name" => { "a" => "b" }).errors).to contain_exactly(a_string_including("name"))
    end

    it "collects the errors of all fields" do
      expect(coerce("limit" => "x", "dry" => "y").errors.size).to eq(2)
    end
  end

  describe "enum on numeric fields" do
    def numeric(type, enum) = described_class.new("properties" => { "n" => { "type" => type, "enum" => enum } })

    it "accepts an integer from the enum" do
      expect(numeric("integer", [ 10, 20, 30 ]).coerce("n" => "20").input).to eq("n" => 20)
    end

    it "refuses an integer outside the enum" do
      result = numeric("integer", [ 10, 20, 30 ]).coerce("n" => "999")

      expect(result.errors).to eq([ "n must be one of 10, 20, 30" ])
    end

    it "accepts a number that equals an enum value" do
      expect(numeric("number", [ 1, 2.5 ]).coerce("n" => "1.0").input).to eq("n" => 1.0)
    end

    it "accepts an integer text for a float enum value" do
      expect(numeric("number", [ 1.0, 2.5 ]).coerce("n" => "1").input).to eq("n" => 1)
    end

    it "refuses a number outside the enum" do
      expect(numeric("number", [ 1, 2.5 ]).coerce("n" => "2.6").errors).to eq([ "n must be one of 1, 2.5" ])
    end

    it "does not constrain an empty enum" do
      expect(numeric("integer", []).coerce("n" => "999").input).to eq("n" => 999)
    end
  end

  describe "#missing_required" do
    it "lists the required fields that are absent or blank" do
      expect(coercer.missing_required({})).to eq(%w[providers])
      expect(coercer.missing_required("providers" => " ")).to eq(%w[providers])
    end

    it "treats a blank value of a required array without minItems as given, which coerce turns into []" do
      expect(coercer.missing_required("providers" => "")).to be_empty
    end

    it "still lists a required array that is omitted or blank when minItems is set" do
      schema["properties"]["providers"]["minItems"] = 1

      expect(coercer.missing_required("providers" => "")).to eq(%w[providers])
      expect(coercer.missing_required({})).to eq(%w[providers])
    end

    it "is empty once they are given" do
      expect(coercer.missing_required("providers" => "gmail")).to be_empty
    end

    it "never lists a required boolean or a hardcoded field" do
      schema["required"] += %w[dry topic]

      expect(coercer.missing_required("providers" => "gmail")).to be_empty
    end
  end

  describe "#hardcoded_values" do
    def hardcoded(properties)
      described_class.new("type" => "object", "properties" => properties).hardcoded_values
    end

    it "uses the const of a scalar field" do
      expect(hardcoded("a" => { "type" => "string", "format" => "hardcoded", "const" => "x" })).to eq("a" => "x")
    end

    it "falls back to the first enum value of a scalar field" do
      expect(hardcoded("a" => { "type" => "string", "format" => "hardcoded", "enum" => %w[x y] })).to eq("a" => "x")
    end

    it "uses all items enum values of an array field" do
      property = { "type" => "array", "format" => "hardcoded", "items" => { "type" => "string", "enum" => %w[x y] } }

      expect(hardcoded("a" => property)).to eq("a" => %w[x y])
    end

    it "uses the const of an array field before its items enum" do
      property = { "type" => "array", "format" => "hardcoded", "const" => %w[z], "items" => { "enum" => %w[x y] } }

      expect(hardcoded("a" => property)).to eq("a" => %w[z])
    end

    it "uses an empty array for an array field without items enum" do
      expect(hardcoded("a" => { "type" => "array", "format" => "hardcoded", "items" => {} })).to eq("a" => [])
    end

    it "skips fields that are not hardcoded" do
      expect(hardcoded("a" => { "type" => "string" })).to eq({})
    end
  end

  describe Orchestration::InitialInputCoercer::Field do
    let(:coercer) { Orchestration::InitialInputCoercer.new(schema) }

    def field(name) = coercer.fields.find { |candidate| candidate.name == name }

    it "casts a string to the field type and returns no error" do
      expect(field("limit").cast("7")).to eq([ 7, nil ])
    end

    it "casts a comma separated string for an array" do
      expect(field("providers").cast("gmail,yahoo")).to eq([ %w[gmail yahoo], nil ])
    end

    it "returns an error message for an invalid value" do
      value, error = field("limit").cast("x")

      expect(value).to be_nil
      expect(error).to be_a(String).and include("limit")
    end
  end
end
