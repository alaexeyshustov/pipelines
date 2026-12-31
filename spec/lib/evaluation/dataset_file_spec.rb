require "rails_helper"

# The file contract (assumed, see the PR 3 plan): line 1 is a header
# {agent_name, description, format: "evaluation_dataset", name, version: 1}; every other line is
# {expected_tool_calls, input, key}. Parse errors are Evaluation::DatasetFile::Error and name the 1-based line.
RSpec.describe Evaluation::DatasetFile do
  let(:fixture_path) { file_fixture("evaluation/datasets/classify_agent/classifier_basics.jsonl") }
  let(:text) { fixture_path.read }
  let(:header) do
    { "agent_name" => "Emails::ClassifyAgent", "description" => "d", "format" => "evaluation_dataset",
      "name" => "Classifier basics", "version" => 1 }
  end
  let(:input) { { "emails" => [ { "id" => "m1", "subject" => "Hello" } ] } }
  let(:key) { Evaluation::ContentKey.call(input:, expected_tool_calls: []) }

  def lines_of(string) = string.lines(chomp: true)

  def file_text(*sample_lines, head: header)
    ([ JSON.generate(head) ] + sample_lines.map { |l| l.is_a?(String) ? l : JSON.generate(l) }).join("\n") << "\n"
  end

  describe ".parse" do
    subject(:parsed) { described_class.parse(text) }

    it "reads the header" do
      expect(parsed.header).to include("agent_name" => "Emails::ClassifyAgent", "name" => "Classifier basics",
                                       "description" => "Hand-written classifier cases")
    end

    it "reads every sample line with its key, input and expected tool calls" do
      expect(parsed.samples.size).to eq(3)
      expect(parsed.samples.first).to eq(
        "key" => "71d1fbabaaec12b3fd1c1c44dc5408c3e70381605a9c5fe0a7053f983b3f1f95",
        "input" => { "emails" => [ { "id" => "m1", "subject" => "Your application for Senior Ruby Engineer at Acme" } ] },
        "expected_tool_calls" => []
      )
    end

    it "treats null and missing expected_tool_calls as []" do
      result = described_class.parse(file_text({ "input" => input, "expected_tool_calls" => nil }, { "input" => { "a" => 1 } }))

      expect(result.samples.pluck("expected_tool_calls")).to eq([ [], [] ])
    end

    it "computes a missing key with Evaluation::ContentKey" do
      result = described_class.parse(file_text({ "input" => input, "expected_tool_calls" => [] }))

      expect(result.samples.first["key"]).to eq(key)
    end

    it "accepts lines that are not sorted by key" do
      sorted = lines_of(text)
      shuffled = [ sorted[0], sorted[3], sorted[1], sorted[2] ].join("\n") << "\n"

      expect(described_class.parse(shuffled).samples.size).to eq(3)
    end

    it "fails on a wrong key, naming the line" do
      bad = file_text({ "input" => input, "expected_tool_calls" => [], "key" => "0" * 64 })

      expect { described_class.parse(bad) }.to raise_error(described_class::Error, /line 2.*key/i)
    end

    it "fails on a duplicate key, naming the second line" do
      line = { "input" => input, "expected_tool_calls" => [], "key" => key }
      other = { "input" => { "a" => 1 }, "expected_tool_calls" => [] }
      other["key"] = Evaluation::ContentKey.call(input: other["input"], expected_tool_calls: [])

      expect { described_class.parse(file_text(line, other, line)) }.to raise_error(described_class::Error, /line 4.*duplicate/i)
    end

    it "fails on a duplicate whose key is only computed" do
      line = { "input" => input, "expected_tool_calls" => [] }

      expect { described_class.parse(file_text(line, line)) }.to raise_error(described_class::Error, /line 3/)
    end

    it "fails on an unknown sample key such as source_run_id" do
      bad = file_text({ "input" => input, "expected_tool_calls" => [], "source_run_id" => 7 })

      expect { described_class.parse(bad) }.to raise_error(described_class::Error, /line 2.*source_run_id/)
    end

    it "fails on a sample without input" do
      expect { described_class.parse(file_text({ "expected_tool_calls" => [] })) }.to raise_error(described_class::Error, /line 2.*input/)
    end

    it "fails on a line that is not JSON, naming the line" do
      expect { described_class.parse(file_text("{not json")) }.to raise_error(described_class::Error, /line 2/)
    end

    it "fails on a wrong format" do
      expect { described_class.parse(file_text(head: header.merge("format" => "other"))) }
        .to raise_error(described_class::Error, /format/)
    end

    it "fails on an unsupported version" do
      expect { described_class.parse(file_text(head: header.merge("version" => 2))) }
        .to raise_error(described_class::Error, /version/)
    end

    it "fails on an empty file" do
      expect { described_class.parse("") }.to raise_error(described_class::Error)
    end

    it "fails with a DatasetFile::Error on text with invalid UTF-8 bytes" do
      expect { described_class.parse("\xff\xfe{\n".b.force_encoding("UTF-8")) }.to raise_error(described_class::Error)
    end

    it "accepts a header-only file as a file with no samples" do
      parsed = described_class.parse(file_text)

      expect(parsed.header).to include("name" => "Classifier basics")
      expect(parsed.samples).to eq([])
    end

    it "accepts a file without a trailing newline" do
      expect(described_class.parse(file_text({ "input" => input }).chomp).samples.size).to eq(1)
    end

    it "fails on a blank line between samples, naming it" do
      expect { described_class.parse(file_text({ "input" => input }, "", { "input" => { "x" => 1 } })) }
        .to raise_error(described_class::Error, /line 3/)
    end

    it "fails on expected_tool_calls that are not an array" do
      expect { described_class.parse(file_text({ "input" => input, "expected_tool_calls" => { "a" => 1 } })) }
        .to raise_error(described_class::Error, /array/)
    end

    it "fails on a sample line that is a JSON array, naming the line" do
      expect { described_class.parse(file_text("[1,2]")) }.to raise_error(described_class::Error, /line 2.*object/)
    end

    it "accepts a generator in the header" do
      result = described_class.parse(file_text(head: header.merge("generator" => "Evaluation::SyntheticDatasetJob")))

      expect(result.header["generator"]).to eq("Evaluation::SyntheticDatasetJob")
    end

    it "fails on a header with an unknown key" do
      expect { described_class.parse(file_text(head: header.merge("owner" => "me"))) }
        .to raise_error(described_class::Error, /line 1.*owner/)
    end

    it "fails on a header without agent_name or name" do
      expect { described_class.parse(file_text(head: header.merge("name" => ""))) }.to raise_error(described_class::Error, /required/)
      expect { described_class.parse(file_text(head: header.except("agent_name"))) }.to raise_error(described_class::Error, /required/)
    end
  end

  describe "the hints header key" do
    let(:hints) { [ "long threads", "non-English subjects" ] }

    it "reads an array of hints and keeps version 1", :aggregate_failures do
      parsed = described_class.parse(file_text({ "input" => input }, head: header.merge("hints" => hints)))

      expect(parsed.header).to include("hints" => hints, "version" => 1)
      expect(described_class::VERSION).to eq(1)
    end

    it "reads a header without hints" do
      expect(described_class.parse(file_text({ "input" => input })).header).not_to have_key("hints")
    end

    it "accepts an empty array" do
      expect(described_class.parse(file_text(head: header.merge("hints" => []))).header).to include("hints" => [])
    end

    [ "a string", 5, { "a" => "b" }, [ "ok", 3 ], [ "ok", nil ], [ "ok", "  " ], [ "" ], [ [ "nested" ] ], nil ].each do |bad|
      it "fails on hints #{bad.inspect}, naming line 1" do
        expect { described_class.parse(file_text(head: header.merge("hints" => bad))) }
          .to raise_error(described_class::Error, /line 1.*hints/i)
      end
    end

    it "round-trips through dump" do
      parsed = described_class.parse(file_text({ "input" => input }, head: header.merge("hints" => hints)))
      dumped = described_class.dump(header: parsed.header, samples: parsed.samples)

      expect(described_class.parse(dumped).header).to include("hints" => hints)
      expect(described_class.dump(header: described_class.parse(dumped).header, samples: parsed.samples)).to eq(dumped)
    end
  end

  describe ".dump" do
    it "round-trips the fixture byte for byte" do
      parsed = described_class.parse(text)

      expect(described_class.dump(header: parsed.header, samples: parsed.samples)).to eq(text)
    end

    it "sorts samples by key, and writes compact deep-sorted JSON with a trailing newline", :aggregate_failures do
      samples = [ { "input" => { "z" => 1, "a" => { "d" => 1, "c" => 2 } }, "expected_tool_calls" => nil },
                  { "input" => input, "expected_tool_calls" => [] } ]

      lines = lines_of(described_class.dump(header: header, samples: samples))

      expect(lines.size).to eq(3)
      keys = lines.drop(1).map { |l| JSON.parse(l)["key"] }
      expect(keys).to eq(keys.sort)
      expect(lines).to include(a_string_including('"input":{"a":{"c":2,"d":1},"z":1}'))
      expect(described_class.dump(header: header, samples: samples)).to end_with("\n")
    end

    it "always writes the key, computed when absent, and [] for nil calls" do
      lines = lines_of(described_class.dump(header: header, samples: [ { "input" => input, "expected_tool_calls" => nil } ]))

      expect(JSON.parse(lines.last)).to eq("expected_tool_calls" => [], "input" => input, "key" => key)
    end

    it "writes the header with sorted keys first" do
      first = lines_of(described_class.dump(header: header, samples: [])).first

      expect(first).to eq(JSON.generate(header))
    end

    it "gives a gate golden case (symbol keys) the same key as its file line" do
      golden = { input: { emails: [ { id: "m1", subject: "Hello" } ] } }
      file = described_class.dump(header: header, samples: [ { "input" => input, "expected_tool_calls" => nil } ])

      expect(JSON.parse(lines_of(file).last)["key"])
        .to eq(Evaluation::ContentKey.call(input: golden[:input], expected_tool_calls: golden[:expected_tool_calls]))
    end
  end

  describe ".path_for" do
    it "joins the agent slug and the parameterized name" do
      expect(described_class.path_for(agent_name: "Emails::ClassifyAgent", name: "Classifier basics"))
        .to eq("classify_agent/classifier_basics.jsonl")
    end

    it "neutralizes traversal in the name" do
      path = described_class.path_for(agent_name: "Emails::ClassifyAgent", name: "../../etc/passwd")

      expect(path).to match(%r{\Aclassify_agent/[a-z0-9_-]+\.jsonl\z})
      expect(path).not_to include("..")
    end

    it "refuses an agent name that does not slug safely" do
      expect { described_class.path_for(agent_name: "../evil", name: "x") }.to raise_error(described_class::Error)
    end

    it "refuses a name with nothing left after parameterizing" do
      expect { described_class.path_for(agent_name: "Emails::ClassifyAgent", name: "///") }.to raise_error(described_class::Error)
    end
  end
end
