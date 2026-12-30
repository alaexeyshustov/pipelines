require "rails_helper"

# Assumed API: DatasetFileImporter.call(path:, root:) -> Result(dataset:, created:, retired:, unretired:);
# every refusal raises Evaluation::DatasetFile::Error. See spec/lib/evaluation/dataset_file_spec.rb for the format.
RSpec.describe Evaluation::DatasetFileImporter do
  include ActiveSupport::Testing::TimeHelpers

  let(:error) { Evaluation::DatasetFile::Error }
  let(:root) { Pathname(Dir.mktmpdir) }
  let(:relative) { "classify_agent/classifier_basics.jsonl" }
  let(:path) { root.join(relative) }
  let(:fixture_text) { file_fixture("evaluation/datasets/classify_agent/classifier_basics.jsonl").read }
  let(:dataset) { Evaluation::Dataset.find_by!(source_path: relative) }

  before { write(relative, fixture_text) }

  after { FileUtils.remove_entry(root) }

  def write(rel, text)
    target = root.join(rel)
    FileUtils.mkdir_p(target.dirname)
    target.write(text)
    target
  end

  def import(file = path) = described_class.call(path: file, root: root)

  def without_line(index)
    lines = fixture_text.lines
    lines.delete_at(index)
    lines.join
  end

  def with_edited_subject(index)
    lines = fixture_text.lines
    edited = JSON.parse(lines[index]).except("key")
    edited["input"]["emails"][0]["subject"] = "Edited subject"
    lines[index] = "#{JSON.generate(edited)}\n"
    lines.join
  end

  describe "a new file" do
    it "creates a file dataset from the header" do
      result = import

      expect(result.dataset).to have_attributes(
        name: "Classifier basics", agent_name: "Emails::ClassifyAgent", description: "Hand-written classifier cases",
        source: "file", source_path: relative
      )
      expect([ result.created, result.retired, result.unretired ]).to eq([ 3, 0, 0 ])
    end

    it "creates the samples with their content keys and no source run", :aggregate_failures do
      import

      samples = dataset.dataset_samples.order(:content_key)
      keys = fixture_text.lines.drop(1).map { |l| JSON.parse(l)["key"] }.sort
      expect(samples.map(&:content_key)).to eq(keys)
      expect(samples.map(&:source_run_id)).to all(be_nil)
      expect(samples.first.input).to eq("emails" => [ { "id" => "m1", "subject" => "Your application for Senior Ruby Engineer at Acme" } ])
      expect(samples.second.expected_tool_calls).to eq([ { "arguments" => { "q" => "offer" }, "name" => "search" } ])
    end

    it "accepts the path as a String" do
      expect(described_class.call(path: path.to_s, root: root).created).to eq(3)
    end
  end

  describe "re-syncing an unchanged file" do
    it "changes nothing, not even updated_at" do
      import
      before_stamps = [ dataset.updated_at, *dataset.dataset_samples.order(:id).pluck(:updated_at) ]

      result = travel(1.hour) { import }

      expect([ result.created, result.retired, result.unretired ]).to eq([ 0, 0, 0 ])
      expect([ dataset.reload.updated_at, *dataset.dataset_samples.order(:id).pluck(:updated_at) ]).to eq(before_stamps)
      expect(dataset.dataset_samples.count).to eq(3)
    end
  end

  describe "a line removed from the file" do
    let(:removed) { dataset.dataset_samples.find_by!(content_key: JSON.parse(fixture_text.lines[2])["key"]) }

    before do
      import
      write(relative, without_line(2))
    end

    it "retires the sample instead of deleting it", :aggregate_failures do
      result = import

      expect(result.retired).to eq(1)
      expect(removed.reload).to be_retired
      expect(dataset.dataset_samples.active.count).to eq(2)
      expect(dataset.dataset_samples.count).to eq(3)
    end

    it "keeps the evaluation samples recorded on it" do
      experiment = create(:evaluation_experiment, dataset: dataset)
      evaluation_sample = create(:evaluation_sample, experiment: experiment, dataset_sample: removed)

      import

      expect(Evaluation::Sample.exists?(evaluation_sample.id)).to be(true)
    end

    it "unretires the same row when the line comes back" do
      import
      write(relative, fixture_text)

      result = import

      expect(result.unretired).to eq(1)
      expect(removed.reload.retired_at).to be_nil
      expect(dataset.dataset_samples.count).to eq(3)
    end
  end

  describe "an edited line" do
    it "retires the old row and creates a new one", :aggregate_failures do
      import
      old_ids = dataset.dataset_samples.ids
      write(relative, with_edited_subject(1))

      result = import

      expect([ result.created, result.retired ]).to eq([ 1, 1 ])
      expect(dataset.dataset_samples.count).to eq(4)
      expect(dataset.dataset_samples.active.count).to eq(3)
      expect(dataset.dataset_samples.retired.pluck(:content_key)).to eq([ JSON.parse(fixture_text.lines[1])["key"] ])
      expect(dataset.dataset_samples.active.ids - old_ids).to have_attributes(size: 1)
    end
  end

  describe "a changed header" do
    it "updates the description" do
      import
      lines = fixture_text.lines
      header = JSON.parse(lines[0]).merge("description" => "Reworded")
      write(relative, [ "#{JSON.generate(header.sort.to_h)}\n", *lines.drop(1) ].join)

      import

      expect(dataset.reload.description).to eq("Reworded")
    end

    it "records the generator in the dataset metadata" do
      lines = fixture_text.lines
      header = JSON.parse(lines[0]).merge("generator" => "Evaluation::SyntheticDatasetJob")
      write(relative, [ "#{JSON.generate(header.sort.to_h)}\n", *lines.drop(1) ].join)

      import

      expect(dataset.metadata).to include("generator" => "Evaluation::SyntheticDatasetJob")
    end

    it "keeps the other metadata keys when the generator is recorded" do
      create(:evaluation_dataset, source: "file", source_path: relative, agent_name: "Emails::ClassifyAgent",
                                  name: "Classifier basics", metadata: { "model" => "m" })
      lines = fixture_text.lines
      header = JSON.parse(lines[0]).merge("generator" => "Evaluation::SyntheticDatasetJob")
      write(relative, [ "#{JSON.generate(header.sort.to_h)}\n", *lines.drop(1) ].join)

      import

      expect(dataset.metadata).to include("model" => "m", "generator" => "Evaluation::SyntheticDatasetJob")
    end

    def write_header(extra)
      lines = fixture_text.lines
      header = JSON.parse(lines[0]).merge(extra)
      write(relative, [ "#{JSON.generate(header.sort.to_h)}\n", *lines.drop(1) ].join)
    end

    it "records the hints exactly as the header says" do
      write_header("hints" => [ "long threads", "spam" ])

      import

      expect(dataset.metadata["hints"]).to eq([ "long threads", "spam" ])
    end

    it "replaces earlier hints instead of merging them", :aggregate_failures do
      create(:evaluation_dataset, source: "file", source_path: relative, agent_name: "Emails::ClassifyAgent",
                                  name: "Classifier basics", metadata: { "model" => "m", "hints" => [ "old one", "spam" ] })
      write_header("hints" => [ "spam", "new one" ])

      import

      expect(dataset.metadata).to include("model" => "m", "hints" => [ "spam", "new one" ])
    end

    it "removes the hints when the header has none", :aggregate_failures do
      create(:evaluation_dataset, source: "file", source_path: relative, agent_name: "Emails::ClassifyAgent",
                                  name: "Classifier basics", metadata: { "model" => "m", "hints" => [ "old one" ] })

      import

      expect(dataset.metadata).to eq("model" => "m")
    end

    it "removes the hints when the header has an empty list" do
      create(:evaluation_dataset, source: "file", source_path: relative, agent_name: "Emails::ClassifyAgent",
                                  name: "Classifier basics", metadata: { "hints" => [ "old one" ] })
      write_header("hints" => [])

      import

      expect(dataset.metadata).not_to have_key("hints")
    end

    it "changes the samples digest when the hints change" do
      import
      before_digest = dataset.reload.samples_digest
      write_header("hints" => [ "spam" ])
      import

      expect(dataset.reload.samples_digest).not_to eq(before_digest)
    end

    it "refuses a header with invalid hints and changes nothing", :aggregate_failures do
      write_header("hints" => "spam")

      expect { import }.to raise_error(error, /hints/)
      expect(Evaluation::Dataset.where(source_path: relative)).to be_empty
    end

    it "refuses a change of agent_name for the same source_path" do
      create(:evaluation_dataset, source: "file", source_path: relative, agent_name: "Emails::OtherAgent", name: "Classifier basics")

      expect { import }.to raise_error(error, /agent/i)
      expect(dataset.agent_name).to eq("Emails::OtherAgent")
    end
  end

  describe "refusals" do
    it "refuses a header agent that does not match the directory slug" do
      other = write("other_agent/classifier_basics.jsonl", fixture_text)

      expect { import(other) }.to raise_error(error, /directory|slug|agent/i)
      expect(Evaluation::Dataset.count).to eq(0)
    end

    it "refuses a file outside the root" do
      outside = Pathname(Dir.mktmpdir).join("classify_agent/classifier_basics.jsonl")
      FileUtils.mkdir_p(outside.dirname)
      outside.write(fixture_text)

      expect { import(outside) }.to raise_error(error, /outside/i)
      expect(Evaluation::Dataset.count).to eq(0)
    ensure
      FileUtils.remove_entry(outside.dirname.dirname) if outside
    end

    it "refuses a path that climbs out of the root with .." do
      sibling = Pathname(Dir.mktmpdir)
      FileUtils.mkdir_p(sibling.join("classify_agent"))
      sibling.join("classify_agent/classifier_basics.jsonl").write(fixture_text)

      expect { import(root.join("..", sibling.basename, relative)) }.to raise_error(error, /outside/i)
    ensure
      FileUtils.remove_entry(sibling) if sibling
    end

    it "refuses an empty file" do
      write(relative, "")

      expect { import }.to raise_error(error)
    end

    it "refuses a missing file" do
      expect { import(root.join("classify_agent/nope.jsonl")) }.to raise_error(error)
    end

    it "refuses an empty file even when the dataset already exists, leaving its samples active" do
      import
      write(relative, "")

      expect { import }.to raise_error(error)
      expect(dataset.dataset_samples.active.count).to eq(3)
    end
  end

  describe "more refusals" do
    it "refuses a header-only file, which the parser accepts" do
      write(relative, fixture_text.lines.first)

      expect(Evaluation::DatasetFile.parse(fixture_text.lines.first).samples).to eq([])
      expect { import }.to raise_error(error, /no samples/)
      expect(Evaluation::Dataset.count).to eq(0)
    end

    it "refuses a header-only file for an existing dataset, leaving its samples active and the header as it was" do
      import
      write(relative, fixture_text.lines.first.sub("Hand-written classifier cases", "Changed"))

      expect { import }.to raise_error(error, /no samples/)
      expect(dataset.dataset_samples.active.count).to eq(3)
      expect(dataset.reload.description).to eq("Hand-written classifier cases")
    end

    it "reports a path that runs through a file as not found" do
      expect { import(path.join("deeper.jsonl")) }.to raise_error(error, /not found/)
    end

    it "refuses a path that is not <agent>/<name>.jsonl, naming the relative path" do
      write("classify_agent/nested/deep.jsonl", fixture_text)
      write("classify_agent/notes.txt", fixture_text)
      write("top_level.jsonl", fixture_text)

      %w[classify_agent/nested/deep.jsonl classify_agent/notes.txt top_level.jsonl].each do |relative_path|
        expect { import(root.join(relative_path)) }.to raise_error(error, /#{Regexp.escape(relative_path)}.*<agent>\/<name>\.jsonl/)
      end
      expect(Evaluation::Dataset.count).to eq(0)
    end

    it "refuses a file with invalid UTF-8 bytes as a DatasetFile::Error, creating nothing" do
      path.binwrite("\xff\xfe{\n".b)

      expect { import }.to raise_error(error)
      expect(Evaluation::Dataset.count).to eq(0)
    end

    it "refuses a path with upper-case letters" do
      write("classify_agent/Basics.jsonl", fixture_text)

      expect { import(root.join("classify_agent/Basics.jsonl")) }.to raise_error(error, /path must look like/)
    end

    it "refuses a symlink inside the root that points outside it" do
      outside = Pathname(Dir.mktmpdir)
      outside.join("secret.jsonl").write(fixture_text)
      FileUtils.mkdir_p(root.join("classify_agent"))
      File.symlink(outside.join("secret.jsonl"), root.join("classify_agent/linked.jsonl"))

      expect { import(root.join("classify_agent/linked.jsonl")) }.to raise_error(error, /outside/)
      expect(Evaluation::Dataset.count).to eq(0)
    ensure
      FileUtils.remove_entry(outside) if outside
    end

    it "refuses a header name that is too long, as a DatasetFile::Error naming the file, and creates nothing" do
      header = JSON.parse(fixture_text.lines.first).merge("name" => "n" * 256)
      write(relative, "#{JSON.generate(header)}\n#{fixture_text.lines.drop(1).join}")

      expect { import }.to raise_error(error, /#{Regexp.escape(relative)}/)
      expect(Evaluation::Dataset.count).to eq(0)
      expect(Evaluation::DatasetSample.count).to eq(0)
    end

    it "does not take over a db dataset that has the same name" do
      db_dataset = create(:evaluation_dataset, name: "Classifier basics", agent_name: "Emails::ClassifyAgent")

      import

      expect(db_dataset.reload).to be_source_db
      expect(db_dataset.dataset_samples.count).to eq(0)
      expect(Evaluation::Dataset.count).to eq(2)
    end
  end

  describe "repeated syncs" do
    it "does not touch retired_at of an already retired sample" do
      import
      write(relative, without_line(2))
      travel_to(1.day.from_now) { import }
      retired_at = dataset.dataset_samples.retired.sole.retired_at

      travel_to(2.days.from_now) { import }

      expect(dataset.dataset_samples.retired.sole.retired_at).to eq(retired_at)
    end

    it "flips an edit back and forth without hitting the content_key unique index", :aggregate_failures do
      import
      write(relative, with_edited_subject(1))
      import
      write(relative, fixture_text)
      back = import

      expect([ back.created, back.retired, back.unretired ]).to eq([ 0, 1, 1 ])
      write(relative, with_edited_subject(1))
      forth = import
      expect([ forth.created, forth.retired, forth.unretired ]).to eq([ 0, 1, 1 ])
      expect(dataset.dataset_samples.count).to eq(4)
    end

    it "reports one created, one retired and one unretired in a single sync" do
      import
      write(relative, without_line(2))
      import
      lines = fixture_text.lines
      lines[1] = with_edited_subject(1).lines[1]
      write(relative, lines.join)

      result = import

      expect([ result.created, result.retired, result.unretired ]).to eq([ 1, 1, 1 ])
    end

    it "leaves samples that have no content key alone" do
      import
      manual = create(:evaluation_dataset_sample, dataset: dataset, content_key: nil)

      import

      expect(manual.reload.retired_at).to be_nil
    end

    it "renames the dataset when the header name changes" do
      import
      renamed = JSON.parse(fixture_text.lines.first).merge("name" => "Renamed")
      write(relative, "#{JSON.generate(renamed)}\n#{fixture_text.lines.drop(1).join}")

      import

      expect(dataset.reload.name).to eq("Renamed")
    end

    it "rolls back a header change when a later sample fails to save" do
      import
      changed = JSON.parse(fixture_text.lines.first).merge("description" => "Changed")
      broken = JSON.generate({ "input" => {}, "expected_tool_calls" => [] })
      write(relative, "#{JSON.generate(changed)}\n#{fixture_text.lines.drop(1).join}#{broken}\n")

      expect { import }.to raise_error(StandardError)
      expect(dataset.reload.description).to eq("Hand-written classifier cases")
      expect(dataset.dataset_samples.count).to eq(3)
    end
  end

  describe "a bad file" do
    it "rolls back: a bad line leaves an existing dataset untouched" do
      import
      write(relative, "#{fixture_text.lines[0]}#{fixture_text.lines[1]}{broken\n")

      expect { import }.to raise_error(error, /line 3/)
      expect(dataset.dataset_samples.active.count).to eq(3)
    end

    it "rolls back: a sample that fails to save leaves no dataset behind" do
      good = JSON.parse(fixture_text.lines[1])
      write(relative, "#{fixture_text.lines[0]}#{JSON.generate(good)}\n#{JSON.generate({ 'input' => {}, 'expected_tool_calls' => [] })}\n")

      expect { import }.to raise_error(StandardError)
      expect(Evaluation::Dataset.count).to eq(0)
      expect(Evaluation::DatasetSample.count).to eq(0)
    end
  end
end
