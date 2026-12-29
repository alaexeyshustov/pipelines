require 'rails_helper'

RSpec.describe Orchestration::SchemaValidator do
  subject(:validator) { described_class.new(schema) }

  describe '#validate!' do
    context 'when schema is nil' do
      let(:schema) { nil }

      it 'passes any input' do
        expect { validator.validate!({ "result" => "anything" }) }.not_to raise_error
      end
    end

    context 'with an object schema' do
      let(:schema) do
        {
          "type" => "object",
          "required" => [ "result" ],
          "properties" => {
            "result" => { "type" => "array" }
          }
        }
      end

      it 'passes when data matches' do
        expect { validator.validate!({ "result" => [ 1, 2, 3 ] }) }.not_to raise_error
      end

      it 'raises when a required key is missing' do
        expect { validator.validate!({}) }
          .to raise_error(described_class::Error, /missing required key: result/)
      end

      it 'raises when the property type is wrong' do
        expect { validator.validate!({ "result" => "a string" }) }
          .to raise_error(described_class::Error, /data\.result must be an array/)
      end

      it 'raises when the top-level value is not an object' do
        expect { validator.validate!([]) }
          .to raise_error(described_class::Error, /data must be an object/)
      end
    end

    context 'with an array schema' do
      let(:schema) { { "type" => "array" } }

      it 'passes for an array' do
        expect { validator.validate!([]) }.not_to raise_error
      end

      it 'raises for a non-array' do
        expect { validator.validate!("text") }
          .to raise_error(described_class::Error, /data must be an array/)
      end
    end

    context 'with nested array items schema' do
      let(:schema) do
        {
          "type" => "object",
          "properties" => {
            "result" => {
              "type" => "array",
              "items" => { "type" => "object", "required" => [ "id" ] }
            }
          }
        }
      end

      it 'raises when an item is missing a required key' do
        expect { validator.validate!({ "result" => [ {} ] }) }
          .to raise_error(described_class::Error, /missing required key: id/)
      end

      it 'passes when all items are valid' do
        expect { validator.validate!({ "result" => [ { "id" => 1 } ] }) }.not_to raise_error
      end
    end

    context 'with a nil property sub-schema' do
      let(:schema) do
        { "type" => "object", "properties" => { "result" => nil } }
      end

      it 'does not raise when the property exists but its sub-schema is nil' do
        expect { validator.validate!({ "result" => "anything" }) }.not_to raise_error
      end
    end

    context 'with string type' do
      let(:schema) { { "type" => "object", "properties" => { "result" => { "type" => "string" } } } }

      it 'passes for a string value' do
        expect { validator.validate!({ "result" => "ok" }) }.not_to raise_error
      end

      it 'raises for a non-string' do
        expect { validator.validate!({ "result" => 42 }) }
          .to raise_error(described_class::Error, /must be a string/)
      end
    end

    context 'with integer type' do
      let(:schema) { { "type" => "object", "properties" => { "count" => { "type" => "integer" } } } }

      it 'passes for an integer' do
        expect { validator.validate!({ "count" => 42 }) }.not_to raise_error
      end

      it 'raises for a float' do
        expect { validator.validate!({ "count" => 1.5 }) }
          .to raise_error(described_class::Error, /must be an integer/)
      end
    end

    context 'with number type' do
      let(:schema) { { "type" => "object", "properties" => { "score" => { "type" => "number" } } } }

      it 'passes for a float' do
        expect { validator.validate!({ "score" => 1.5 }) }.not_to raise_error
      end

      it 'passes for an integer' do
        expect { validator.validate!({ "score" => 42 }) }.not_to raise_error
      end

      it 'raises for a non-numeric' do
        expect { validator.validate!({ "score" => "high" }) }
          .to raise_error(described_class::Error, /must be a number/)
      end
    end

    context 'with boolean type' do
      let(:schema) { { "type" => "object", "properties" => { "flag" => { "type" => "boolean" } } } }

      it 'passes for true' do
        expect { validator.validate!({ "flag" => true }) }.not_to raise_error
      end

      it 'passes for false' do
        expect { validator.validate!({ "flag" => false }) }.not_to raise_error
      end

      it 'raises for a non-boolean' do
        expect { validator.validate!({ "flag" => "yes" }) }
          .to raise_error(described_class::Error, /must be a boolean/)
      end
    end

    context 'with an object schema that has no properties key' do
      let(:schema) { { "type" => "object", "required" => [ "id" ] } }

      it 'validates required keys without iterating properties' do
        expect { validator.validate!({ "id" => 1, "extra" => "ok" }) }.not_to raise_error
      end

      it 'raises when a required key is missing' do
        expect { validator.validate!({}) }
          .to raise_error(described_class::Error, /missing required key: id/)
      end
    end

    context 'when a schema property key is absent from the data' do
      let(:schema) do
        {
          "type" => "object",
          "properties" => { "name" => { "type" => "string" } }
        }
      end

      it 'skips validation for the absent property' do
        expect { validator.validate!({}) }.not_to raise_error
      end
    end

    context 'when a nested sub-schema has no type key' do
      let(:schema) do
        {
          "type" => "object",
          "properties" => { "meta" => {} }
        }
      end

      it 'passes without raising for any value' do
        expect { validator.validate!({ "meta" => "anything" }) }.not_to raise_error
      end
    end

    context 'with a union type' do
      let(:schema) { { "type" => "object", "properties" => { "v" => { "type" => %w[string null] } } } }

      it 'passes for each listed type' do
        expect { validator.validate!({ "v" => "x" }) }.not_to raise_error
        expect { validator.validate!({ "v" => nil }) }.not_to raise_error
      end

      it 'raises for a type outside the union' do
        expect { validator.validate!({ "v" => 5 }) }
          .to raise_error(described_class::Error, /data\.v must be/)
      end

      it 'accepts integer and number members together' do
        union = described_class.new({ "type" => %w[integer boolean] })

        expect { union.validate!(true) }.not_to raise_error
        expect { union.validate!(1) }.not_to raise_error
        expect { union.validate!(1.5) }.to raise_error(described_class::Error)
      end

      it 'accepts null and a conforming object for an object member' do
        union = described_class.new({ "type" => %w[object null], "required" => [ "id" ] })

        expect { union.validate!(nil) }.not_to raise_error
        expect { union.validate!({ "id" => 1 }) }.not_to raise_error
      end

      it 'validates the object member and rejects other types' do
        union = described_class.new({ "type" => %w[object null], "required" => [ "id" ] })

        expect { union.validate!({}) }.to raise_error(described_class::Error, /missing required key: id/)
        expect { union.validate!("text") }.to raise_error(described_class::Error)
      end
    end

    context 'with the null type' do
      let(:schema) { { "type" => "object", "properties" => { "v" => { "type" => "null" } } } }

      it 'passes for nil' do
        expect { validator.validate!({ "v" => nil }) }.not_to raise_error
      end

      it 'raises for a non-nil value' do
        expect { validator.validate!({ "v" => "x" }) }
          .to raise_error(described_class::Error, /data\.v must be (a )?null/)
      end
    end

    context 'with an enum at a property' do
      let(:schema) { { "type" => "object", "properties" => { "kind" => { "type" => "string", "enum" => %w[a b] } } } }

      it 'passes for a listed value' do
        expect { validator.validate!({ "kind" => "a" }) }.not_to raise_error
      end

      it 'raises for an unlisted value, naming the path' do
        expect { validator.validate!({ "kind" => "c" }) }
          .to raise_error(described_class::Error, /data\.kind must be one of/)
      end
    end

    context 'with an enum at the root' do
      let(:schema) { { "type" => "string", "enum" => %w[gmail yahoo] } }

      it 'passes for a listed value' do
        expect { validator.validate!("gmail") }.not_to raise_error
      end

      it 'raises for an unlisted value' do
        expect { validator.validate!("outlook") }.to raise_error(described_class::Error, /data must be one of/)
      end
    end

    context 'with an enum and no type' do
      let(:schema) { { "enum" => [ 1, "x", nil ] } }

      it 'checks membership of any value' do
        expect { validator.validate!(nil) }.not_to raise_error
        expect { validator.validate!("y") }.to raise_error(described_class::Error, /one of/)
      end
    end

    context 'with an enum in array items' do
      let(:schema) do
        { "type" => "object",
          "properties" => { "tags" => { "type" => "array", "items" => { "type" => "string", "enum" => %w[x y] } } } }
      end

      it 'passes when every item is listed' do
        expect { validator.validate!({ "tags" => %w[x y x] }) }.not_to raise_error
      end

      it 'raises for an unlisted item, naming its index' do
        expect { validator.validate!({ "tags" => %w[x z] }) }
          .to raise_error(described_class::Error, /data\.tags\[1\] must be one of/)
      end
    end

    it 'is checked together with the type' do
      strict = described_class.new({ "type" => "string", "enum" => %w[a] })

      expect { strict.validate!(1) }.to raise_error(described_class::Error, /must be a string/)
    end
  end
end
