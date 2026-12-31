require "rails_helper"

# Checks committed app data, not one class, so the file name does not follow the described class.
RSpec.describe Evaluation::DatasetFile do # rubocop:disable RSpec/SpecFilePathFormat
  describe "tracked files under evals/datasets" do
  it "has at least one tracked file" do
    expect(Rails.root.join("evals/datasets").glob("**/*.jsonl")).not_to be_empty
  end

  Rails.root.join("evals/datasets").glob("**/*.jsonl").sort.each do |file|
    describe file.relative_path_from(Rails.root.join("evals/datasets")).to_s do
      let(:root) { Rails.root.join("evals/datasets") }
      let(:relative) { file.relative_path_from(root).to_s }
      let(:parsed) { described_class.parse(file.read) }

      it "parses with DatasetFile and has samples" do
        expect(parsed.samples).not_to be_empty
      end

      it "sits in a directory named after the header agent's slug" do
        expect(relative.split("/").first).to eq(described_class.agent_slug(parsed.header["agent_name"]))
      end

      it "has a path the dataset source_path format accepts" do
        expect(relative).to match(Evaluation::Dataset::SOURCE_PATH_FORMAT)
      end

      it "imports with the importer's checks" do
        result = Evaluation::DatasetFileImporter.call(path: file, root: root)

        expect(result.created).to eq(parsed.samples.size)
        expect(result.dataset.source_path).to eq(relative)
      end

      it "is in canonical form (re-dumping gives the same text)" do
        expect(described_class.dump(header: parsed.header, samples: parsed.samples)).to eq(file.read)
      end
    end
  end
  end
end
