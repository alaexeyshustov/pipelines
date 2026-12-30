module Evaluation
  # Syncs one tracked dataset file into the database. A line that left the file retires its sample (kept, with
  # its recorded results); a line that comes back unretires it; an edited line retires the old row and adds a
  # new one. Nothing is ever destroyed. All or nothing: any refusal raises DatasetFile::Error and changes nothing.
  class DatasetFileImporter
    Result = Data.define(:dataset, :created, :retired, :unretired)

    def self.call(path:, root:)
      new(path:, root:).call
    end

    def initialize(path:, root:)
      @path = Pathname(path)
      @root = Pathname(root)
    end

    def call
      relative, text = read
      parsed = DatasetFile.parse(text)
      raise DatasetFile::Error, "#{relative}: the file has no samples" if parsed.samples.empty?

      check_agent_directory(parsed.header, relative)
      ApplicationRecord.transaction { sync(parsed, relative) }
    rescue ActiveRecord::RecordInvalid => e
      raise DatasetFile::Error, "#{relative}: #{e.message}"
    end

    private

    # The path relative to the root and the file text; refuses a missing file or one outside the root.
    def read
      real_root = @root.realpath
      real = @path.realpath
      relative = real.relative_path_from(real_root).to_s
      raise DatasetFile::Error, "#{@path} is outside #{@root}" if relative == ".." || relative.start_with?("../")
      raise DatasetFile::Error, "#{relative}: path must look like <agent>/<name>.jsonl" unless Dataset::SOURCE_PATH_FORMAT.match?(relative)

      [ relative, real.read ]
    rescue Errno::ENOENT, Errno::ENOTDIR
      raise DatasetFile::Error, "#{@path} not found"
    rescue Errno::EISDIR
      raise DatasetFile::Error, "#{@path} is a directory, not a file"
    end

    def check_agent_directory(header, relative)
      return if DatasetFile.agent_slug(header["agent_name"].to_s) == relative.split("/").first

      raise DatasetFile::Error, "#{relative}: header agent #{header['agent_name']} does not match the directory slug"
    end

    def sync(parsed, relative)
      dataset = upsert_dataset(parsed.header, relative)
      existing = existing_samples(dataset)
      wanted = parsed.samples.index_by { |sample| sample["key"].to_s }

      Result.new(dataset:, created: create_new(dataset, wanted, existing), retired: retire_gone(wanted, existing),
                 unretired: unretire_back(wanted, existing))
    end

    def existing_samples(dataset)
      dataset.dataset_samples.where.not(content_key: nil).to_a.index_by { |row| row.content_key.to_s }
    end

    def create_new(dataset, wanted, existing)
      wanted.except(*existing.keys).each_value { |sample| create_sample(dataset, sample) }.size
    end

    def unretire_back(wanted, existing)
      existing.values_at(*wanted.keys).compact.select(&:retired?).each { |row| row.update!(retired_at: nil) }.size
    end

    def retire_gone(wanted, existing)
      existing.except(*wanted.keys).values.reject(&:retired?).each { |row| row.update!(retired_at: Time.current) }.size
    end

    def upsert_dataset(header, relative)
      dataset = Dataset.find_by(source_path: relative)
      return create_dataset(header, relative) unless dataset

      raise DatasetFile::Error, "#{relative}: the file's agent #{header['agent_name']} differs from the dataset's" if dataset.agent_name != header["agent_name"]

      dataset.update!(name: header["name"].to_s, description: header["description"]&.to_s, metadata: metadata_for(dataset, header))
      dataset
    end

    def create_dataset(header, relative)
      Dataset.create!(name: header["name"].to_s, agent_name: header["agent_name"].to_s, description: header["description"]&.to_s,
                      source: "file", source_path: relative, metadata: metadata_for(nil, header))
    end

    # The dataset's metadata with the header's generator merged in (unchanged when the header names none) and its
    # hints set from the header, or removed when the header has none.
    def metadata_for(dataset, header)
      metadata = dataset&.metadata || {}
      metadata = metadata.merge("generator" => header["generator"].to_s) if header["generator"].present?
      hints = Array(header["hints"])
      hints.empty? ? metadata.except("hints") : metadata.merge("hints" => hints)
    end

    def create_sample(dataset, sample)
      DatasetSample.create!(dataset:, input: sample["input"], expected_tool_calls: sample["expected_tool_calls"],
                            content_key: sample["key"])
    end
  end
end
