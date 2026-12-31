require "rails_helper"

# Assumed API: DatasetFileExporter.call(dataset:, root:) -> Pathname of the written file; every refusal raises
# Evaluation::DatasetFile::Error.
RSpec.describe Evaluation::DatasetFileExporter do
  let(:error) { Evaluation::DatasetFile::Error }
  let(:agent_name) { "Emails::ClassifyAgent" }
  let(:root) { Pathname(Dir.mktmpdir) }
  let(:relative) { "classify_agent/classifier_basics.jsonl" }
  let(:target) { root.join(relative) }
  let(:dataset) do
    create(:evaluation_dataset, name: "Classifier basics", agent_name: agent_name, description: "Synthetic classifier cases")
  end
  let(:first_input) { { "emails" => [ { "id" => "m1", "subject" => "Invented offer from Initech" } ] } }
  let(:second_input) { { "emails" => [ { "id" => "m2", "subject" => "Invented newsletter about birds" } ] } }
  let!(:first_sample) { create(:evaluation_dataset_sample, dataset:, input: first_input, expected_tool_calls: nil) }
  let!(:second_sample) { create(:evaluation_dataset_sample, dataset:, input: second_input, expected_tool_calls: []) }

  after { FileUtils.remove_entry(root) }

  def export = described_class.call(dataset: dataset, root: root)

  def files = Dir.glob(root.join("**/*"), File::FNM_DOTMATCH).select { |f| File.file?(f) }

  def expect_nothing_changed
    expect(files).to eq([])
    expect(dataset.reload).to have_attributes(source: "db", source_path: nil)
    expect(dataset.dataset_samples.pluck(:content_key)).to all(be_nil)
  end

  def stub_failing_rename
    seen = {}
    allow(File).to receive(:rename) do |from, to|
      seen.update(from: Pathname(from), to: Pathname(to), from_existed: File.exist?(from))
      raise Errno::EIO
    end
    seen
  end

  describe "a clean synthetic dataset" do
    it "writes the file under the root and returns its path" do
      expect(export).to eq(target)
      expect(target).to be_file
    end

    it "writes a file DatasetFile can parse back to the header and the samples" do
      export
      parsed = Evaluation::DatasetFile.parse(target.read)

      expect(parsed.header).to include("agent_name" => agent_name, "name" => "Classifier basics", "description" => "Synthetic classifier cases")
      expect(parsed.samples.pluck("input")).to contain_exactly(first_input, second_input)
    end

    it "marks the dataset as a file dataset and stores each sample's content key" do
      export

      expect(dataset.reload).to have_attributes(source: "file", source_path: relative)
      expect(first_sample.reload.content_key).to eq(Evaluation::ContentKey.call(input: first_input, expected_tool_calls: nil))
      expect(second_sample.reload.content_key).to eq(Evaluation::ContentKey.call(input: second_input, expected_tool_calls: []))
    end

    it "creates the agent directory when missing" do
      expect { export }.to change { root.join("classify_agent").directory? }.from(false).to(true)
    end

    it "leaves retired samples out of the file and without a key" do
      retired = create(:evaluation_dataset_sample, dataset:, input: { "x" => "retired invented" }, retired_at: Time.current)

      export

      expect(Evaluation::DatasetFile.parse(target.read).samples.size).to eq(2)
      expect(retired.reload.content_key).to be_nil
    end

    it "round-trips byte for byte through the importer" do
      export
      original = target.read
      dataset.dataset_samples.delete_all
      dataset.delete

      imported = Evaluation::DatasetFileImporter.call(path: target, root: root).dataset
      header = Evaluation::DatasetFile.parse(original).header
      samples = imported.dataset_samples.active.map { |s| { "input" => s.input, "expected_tool_calls" => s.expected_tool_calls } }

      expect(Evaluation::DatasetFile.dump(header:, samples:)).to eq(original)
      expect(target.read).to eq(original)
    end
  end

  describe "the generator" do
    it "writes the dataset's generator into the header" do
      dataset.update!(metadata: { "generator" => "Evaluation::SyntheticDatasetJob" })
      export

      expect(Evaluation::DatasetFile.parse(target.read).header).to include("generator" => "Evaluation::SyntheticDatasetJob")
    end

    it "leaves the generator out when the dataset has none" do
      export

      expect(Evaluation::DatasetFile.parse(target.read).header).not_to have_key("generator")
    end
  end

  describe "the hints" do
    def header = Evaluation::DatasetFile.parse(target.read).header

    it "writes the dataset's hints into the header" do
      dataset.update!(metadata: { "generator" => "Evaluation::SyntheticDatasetJob", "hints" => [ "long threads", "spam" ] })
      export

      expect(header).to include("hints" => [ "long threads", "spam" ], "version" => 1)
    end

    [ {}, { "hints" => [] }, { "hints" => nil }, { "generator" => "g" } ].each do |metadata|
      it "writes no hints key for metadata #{metadata.inspect}" do
        dataset.update!(metadata: metadata)
        export

        expect(target.read.lines.first).not_to include("hints")
      end
    end

    it "gives the same file as before for a dataset without hints" do
      dataset.update!(metadata: { "hints" => [] })
      export
      with_empty = target.read
      FileUtils.rm_f(target)
      dataset.update!(metadata: {}, source: "db", source_path: nil)
      export

      expect(target.read).to eq(with_empty)
    end

    it "writes a file that parses and dumps back byte for byte" do
      dataset.update!(metadata: { "hints" => [ "long threads", "spam" ] })
      export
      parsed = Evaluation::DatasetFile.parse(target.read)

      expect(Evaluation::DatasetFile.dump(header: parsed.header, samples: parsed.samples)).to eq(target.read)
    end
  end

  describe "refusals" do
    it "refuses a sample with expected tool calls, touching nothing" do
      second_sample.update!(expected_tool_calls: [ { "name" => "lookup", "arguments" => { "q" => "x" } } ])

      expect { export }.to raise_error(error, /expected_tool_calls|tool calls/i)
      expect_nothing_changed
    end

    it "refuses a dataset with a seeded sample (source_run_id), touching nothing" do
      first_sample.update!(source_run_id: 12)

      expect { export }.to raise_error(error, /source_run_id|production|seeded/i)
      expect_nothing_changed
    end

    it "refuses verbatim production text, touching nothing, without echoing it" do
      text = "Dear Maria Schmidt, your interview at Acme Corp is confirmed for Monday"
      create_completed_agent_runs(agent_name, 1).first.update!(input: { "emails" => [ { "id" => "p1", "body" => text } ] })
      first_sample.update!(input: { "emails" => [ { "id" => "m1", "body" => "FYI: #{text}" } ] })

      expect { export }.to raise_error(error) { |e| expect(e.message).not_to include("Maria", "Acme") }
      expect_nothing_changed
    end

    it "refuses local database ids in the inputs, touching nothing" do
      first_sample.update!(input: { "emails" => [ { "id" => 4711, "subject" => "Invented" } ] })

      expect { export }.to raise_error(error, /id/i)
      expect_nothing_changed
    end

    it "refuses two active samples with the same content" do
      second_sample.update!(input: first_input, expected_tool_calls: nil)

      expect { export }.to raise_error(error, /duplicate/i)
      expect_nothing_changed
    end

    it "refuses a dataset without an agent" do
      dataset.update!(agent_name: nil)

      expect { export }.to raise_error(error)
      expect_nothing_changed
    end

    it "refuses a dataset that already is a file dataset" do
      dataset.update!(source: "file", source_path: relative)

      expect { export }.to raise_error(error)
      expect(files).to eq([])
    end

    it "refuses a source_path another dataset already holds" do
      create(:evaluation_dataset, source: "file", source_path: relative, agent_name: agent_name)

      expect { export }.to raise_error(error, /taken|exists|path/i)
      expect_nothing_changed
    end

    it "refuses to overwrite an existing file, leaving it as it was" do
      FileUtils.mkdir_p(target.dirname)
      target.write("keep me")

      expect { export }.to raise_error(error, /exists/i)
      expect(target.read).to eq("keep me")
      expect(dataset.reload).to be_source_db
    end
  end

  describe "more refusals" do
    it "refuses a dataset whose samples are all retired (a file with only a header), touching nothing" do
      dataset.dataset_samples.update_all(retired_at: Time.current)

      expect { export }.to raise_error(error, /no active samples/)
      expect_nothing_changed
    end

    it "refuses a name that leaves no safe file name, touching nothing" do
      dataset.update!(name: "///")

      expect { export }.to raise_error(error, /safe file path/)
      expect_nothing_changed
    end

    it "keeps a traversal name inside the root" do
      dataset.update!(name: "../../evil")

      written = export

      expect(written).to eq(root.join("classify_agent/evil.jsonl"))
      expect(written).to exist
    end

    it "refuses a taken path before looking at the file system" do
      create(:evaluation_dataset, source: "file", source_path: relative, agent_name: agent_name)
      FileUtils.rm_rf(root.join("classify_agent"))

      expect { export }.to raise_error(error, /taken/)
      expect(root.join("classify_agent")).not_to exist
    end

    it "refuses a dangling symlink at the target path" do
      FileUtils.mkdir_p(target.dirname)
      File.symlink(root.join("nowhere"), target)

      expect { export }.to raise_error(error, /exists/)
      expect(root.join("nowhere")).not_to exist
      expect(dataset.reload).to be_source_db
    end

    it "refuses an agent directory that is a symlink out of the root, leaving no temp file or database change", :aggregate_failures do
      outside = Pathname(Dir.mktmpdir)
      File.symlink(outside, root.join("classify_agent"))

      expect { export }.to raise_error(error, /outside/)
      expect(Dir.children(outside)).to eq([])
      expect(dataset.reload).to be_source_db
      expect(dataset.dataset_samples.pluck(:content_key)).to all(be_nil)
    ensure
      FileUtils.remove_entry(outside) if outside
    end

    it "ignores retired samples when checking for duplicates and seeded runs" do
      create(:evaluation_dataset_sample, dataset: dataset, input: first_input, expected_tool_calls: nil,
                                         retired_at: Time.current, source_run_id: 3)

      expect(export).to eq(target)
      expect(dataset.dataset_samples.active.count).to eq(2)
    end

    it "does not let a failed refusal after a partial check change a second export" do
      dataset.dataset_samples.first.update!(source_run_id: 5)
      expect { export }.to raise_error(error)
      dataset.dataset_samples.first.update!(source_run_id: nil)

      expect(export).to eq(target)
    end

    it "refuses text copied from a failed production run too" do
      text = "Dear Maria Schmidt, your interview at Acme Corp is confirmed for Monday"
      run = create_completed_agent_runs(agent_name, 1).first
      run.update!(status: "failed", input: { "body" => text })
      first_sample.update!(input: { "body" => text.upcase })

      expect { export }.to raise_error(error, /copies production text/)
      expect_nothing_changed
    end
  end

  describe "when writing fails" do
    it "cleans up the temp file and rolls back when writing the temp file raises" do
      allow_any_instance_of(Pathname).to receive(:write).and_raise(Errno::ENOSPC) # rubocop:disable RSpec/AnyInstance

      expect { export }.to raise_error(Errno::ENOSPC)
      expect(files).to eq([])
      expect_nothing_changed
    end

    it "removes a half-written temp file" do
      allow_any_instance_of(Pathname).to receive(:write) do |path, _text| # rubocop:disable RSpec/AnyInstance
        File.write(path, "partial")
        raise Errno::EIO
      end

      expect { export }.to raise_error(Errno::EIO)
      expect(files).to eq([])
    end

    it "rolls back the database when a sample cannot be updated, writing no file" do
      allow_any_instance_of(Evaluation::DatasetSample).to receive(:update!).and_raise(ActiveRecord::RecordInvalid) # rubocop:disable RSpec/AnyInstance

      expect { export }.to raise_error(ActiveRecord::RecordInvalid)
      expect(files).to eq([])
      expect(dataset.reload).to be_source_db
    end

    it "can be retried after a failure" do
      stub_failing_rename
      expect { export }.to raise_error(Errno::EIO)
      allow(File).to receive(:rename).and_call_original

      expect(export).to eq(target)
      expect(target).to exist
    end

    it "writes a temp file next to the target, renames it last, and cleans up when the rename raises", :aggregate_failures do
      seen = stub_failing_rename

      expect { export }.to raise_error(Errno::EIO)

      expect(seen).to include(to: target, from_existed: true)
      expect(seen[:from].dirname).to eq(target.dirname)
      expect(files).to eq([])
      expect(dataset.reload).to be_source_db
      expect(dataset.dataset_samples.pluck(:content_key)).to all(be_nil)
    end
  end
end
