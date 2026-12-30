require "securerandom"

module Evaluation
  # Writes a db dataset of generated inputs to a tracked file and turns the dataset into a file dataset.
  # Refuses seeded samples (their expected tool calls carry real tool results), text copied from production,
  # local database ids, duplicate samples and any path that is taken or already holds a file. The database
  # changes and the file write happen together: the file is written to a temp file and renamed last.
  class DatasetFileExporter
    def self.call(dataset:, root:)
      new(dataset:, root:).call
    end

    def initialize(dataset:, root:)
      @dataset = dataset
      @root = Pathname(root)
    end

    def call
      samples = active_samples
      check_dataset(samples)
      relative = DatasetFile.path_for(agent_name: agent_name, name: @dataset.name)
      check_path(relative)
      check_content(samples)

      target = @root.join(relative)
      write(target, temp_path(target), relative, samples)
      target
    end

    private

    def agent_name = @dataset.agent_name.to_s

    def active_samples = @dataset.dataset_samples.active.order(:id).to_a

    def check_dataset(samples)
      raise DatasetFile::Error, "dataset #{@dataset.id} is already a file dataset" if @dataset.source_file?
      raise DatasetFile::Error, "dataset #{@dataset.id} has no agent" if agent_name.empty?
      raise DatasetFile::Error, "dataset #{@dataset.id} has no active samples" if samples.empty?

      check_samples(samples)
    end

    def check_samples(samples)
      raise DatasetFile::Error, "dataset #{@dataset.id} holds samples seeded from production runs (source_run_id)" if samples.any?(&:source_run_id)
      return if samples.none? { |sample| sample.expected_tool_calls.present? }

      # The guard only scans inputs, so tool calls (which can carry real tool results) are not exported.
      raise DatasetFile::Error, "dataset #{@dataset.id} has samples with expected_tool_calls, which the export guard does not check"
    end

    def check_path(relative)
      raise DatasetFile::Error, "#{relative} is taken by another dataset" if Dataset.exists?(source_path: relative)
      raise DatasetFile::Error, "#{relative} already exists" if File.exist?(@root.join(relative)) || File.symlink?(@root.join(relative))
    end

    def check_content(samples)
      keys = samples.map { |sample| key_of(sample) }
      raise DatasetFile::Error, "dataset #{@dataset.id} has duplicate samples" if keys.uniq.size != keys.size

      violations = DatasetExportGuard.call(
        inputs: samples.map(&:input),
        production_inputs: Orchestration::AgentRunsQuery.production_inputs(agent_name: agent_name)
      )
      raise DatasetFile::Error, "export refused: #{violations.join('; ')}" if violations.any?
    end

    def key_of(sample) = ContentKey.call(input: sample.input, expected_tool_calls: sample.expected_tool_calls)

    def write(target, temp, relative, samples)
      ApplicationRecord.transaction do
        mark_as_file(relative, samples)
        write_temp(temp, file_text(samples))
        File.rename(temp, target)
      end
    rescue StandardError
      FileUtils.rm_f(temp)
      @dataset.reload
      raise
    end

    def temp_path(target) = target.dirname.join(".#{target.basename}.#{SecureRandom.hex(4)}.tmp")

    def mark_as_file(relative, samples)
      @dataset.update!(source: "file", source_path: relative)
      samples.each { |sample| sample.update!(content_key: key_of(sample)) }
    end

    def file_text(samples)
      rows = samples.map { |sample| { "input" => sample.input, "expected_tool_calls" => sample.expected_tool_calls } }
      DatasetFile.dump(header: header, samples: rows)
    end

    def header
      generator = @dataset.metadata&.dig("generator").presence
      hints = Array(@dataset.metadata&.dig("hints")).presence
      { "agent_name" => agent_name, "description" => @dataset.description.to_s, "format" => DatasetFile::FORMAT,
        "generator" => generator, "hints" => hints, "name" => @dataset.name, "version" => DatasetFile::VERSION }.compact
    end

    def write_temp(temp, text)
      directory = temp.dirname
      FileUtils.mkdir_p(directory)
      raise DatasetFile::Error, "#{directory} is outside #{@root}" unless directory.realpath.to_s.start_with?("#{@root.realpath}/")

      temp.write(text)
    end
  end
end
