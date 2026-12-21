require "rails_helper"

RSpec.describe Evaluation::CassetteSweep do
  let(:library) { Pathname(Dir.mktmpdir) }
  let(:dir) { library.join("evals") }

  after { FileUtils.rm_rf(library) }

  def touch(relative)
    path = library.join(relative)
    FileUtils.mkdir_p(path.dirname)
    FileUtils.touch(path)
    path.to_s
  end

  describe ".orphans" do
    it "returns the .yml files whose library-relative name (without .yml) is not referenced" do
      kept = touch("evals/emails_classifier/aaa-m_1.yml")
      orphan = touch("evals/emails_classifier/bbb-m_1.yml")
      touch("evals/emails_classifier/notes.txt")

      result = described_class.orphans(dir:, referenced: [ "evals/emails_classifier/aaa-m_1" ])

      expect(result.map(&:to_s)).to eq([ orphan ])
      expect(result.map(&:to_s)).not_to include(kept)
    end

    it "returns nothing when every cassette is referenced" do
      touch("evals/x/a-m.yml")

      expect(described_class.orphans(dir:, referenced: [ "evals/x/a-m" ])).to eq([])
    end

    it "finds orphans in nested subdirectories and leaves referenced nested ones" do
      orphan = touch("evals/a/b/deep-m.yml")
      touch("evals/a/b/kept-m.yml")

      result = described_class.orphans(dir:, referenced: [ "evals/a/b/kept-m" ])

      expect(result.map(&:to_s)).to eq([ orphan ])
    end

    it "does not match a reference by basename alone" do
      orphan = touch("evals/a/same-m.yml")

      expect(described_class.orphans(dir:, referenced: [ "evals/b/same-m", "same-m" ]).map(&:to_s)).to eq([ orphan ])
    end

    it "returns [] for a missing directory" do
      expect(described_class.orphans(dir: library.join("nope"), referenced: [])).to eq([])
    end

    context "when a case is recorded under a different model" do
      let(:key) { "a1" * 32 }
      let(:other_key) { "b2" * 32 }

      it "does not orphan a cassette whose <agent>/<content key> is referenced under another model" do
        touch("evals/x/#{key}-other_model.yml")

        expect(described_class.orphans(dir:, referenced: [ "evals/x/#{key}-m" ])).to eq([])
      end

      it "orphans a cassette whose content key is not referenced, whatever the model" do
        orphan = touch("evals/x/#{other_key}-m.yml")

        expect(described_class.orphans(dir:, referenced: [ "evals/x/#{key}-m" ]).map(&:to_s)).to eq([ orphan ])
      end

      it "does not match the same content key under another agent" do
        orphan = touch("evals/y/#{key}-m.yml")

        expect(described_class.orphans(dir:, referenced: [ "evals/x/#{key}-m" ]).map(&:to_s)).to eq([ orphan ])
      end

      it "splits on the 64 hex characters, so hyphens in the model do not matter" do
        touch("evals/x/#{key}-openai_gpt-4.1-mini.yml")

        expect(described_class.orphans(dir:, referenced: [ "evals/x/#{key}-m" ])).to eq([])
      end
    end

    context "when the directory path contains glob metacharacters" do
      let(:root) { Pathname(Dir.mktmpdir) }
      let(:library) { root.join("a[b]c{d,e}*?") }

      after { FileUtils.rm_rf(root) }

      it "still finds the orphans and leaves the referenced cassettes" do
        orphan = touch("evals/x/#{"c3" * 32}-m.yml")
        touch("evals/x/#{"a1" * 32}-m.yml")

        result = described_class.orphans(dir:, referenced: [ "evals/x/#{"a1" * 32}-m" ])

        expect(result.map(&:to_s)).to eq([ orphan ])
      end
    end
  end
end
