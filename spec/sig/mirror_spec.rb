require "spec_helper"

RSpec.describe "sig/ mirrors the source tree" do # rubocop:disable RSpec/DescribeClass
  let(:root) { File.expand_path("../..", __dir__) }
  let(:steepfile) { File.read(File.join(root, "Steepfile")) }

  it "has a source file for every app/ and lib/ signature" do
    orphans = Dir.glob("sig/{app,lib}/**/*.rbs", base: root).reject do |sig|
      File.exist?(File.join(root, sig.delete_prefix("sig/").delete_suffix(".rbs") + ".rb"))
    end

    expect(orphans).to be_empty, "move shims to sig/shims/ or delete stale signatures: #{orphans.join(', ')}"
  end

  it "does not grow the Steepfile ignore list beyond known gaps" do
    allowed = %w[
      lib/view_primitives
      app/models/concerns
      app/models/orchestration/schema_builder/parser.rb
    ]
    ignored = steepfile.scan(/^\s*ignore\s+"([^"]+)"/).flatten

    expect(ignored - allowed).to be_empty
  end

  it "mirrors every Steep-checked Ruby file with a matching sig/*.rbs file" do
    checked = steepfile.scan(/^\s*check\s+"([^"]+)"/).flatten
    ignored = steepfile.scan(/^\s*ignore\s+"([^"]+)"/).flatten + %w[lib/rubocop/cop/app_cops.rb lib/emails/adapters.rb]

    missing = checked.flat_map { |dir| Dir.glob("#{dir}/**/*.rb", base: root) }.reject do |rel|
      ignored.any? { |prefix| rel == prefix || rel.start_with?("#{prefix}/") } ||
        File.exist?(File.join(root, "sig", rel.sub(/\.rb\z/, ".rbs")))
    end

    expect(missing).to be_empty
  end
end
