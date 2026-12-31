module Evaluation
  # The tracked dataset file format: a header line, then one sample per line, as compact deep-sorted JSON.
  #
  #   {"agent_name":"Emails::ClassifyAgent","description":"...","format":"evaluation_dataset","generator":"...","name":"...","version":1}
  #   (generator is optional: the class that produced the samples; hints is optional: an array of non-blank strings)
  #   {"expected_tool_calls":[],"input":{...},"key":"<ContentKey>"}
  #
  # Pure: no database, no file system. Every refusal raises DatasetFile::Error and names the 1-based line.
  module DatasetFile
    class Error < StandardError; end

    Parsed = Data.define(:header, :samples)

    FORMAT = "evaluation_dataset".freeze
    VERSION = 1
    HEADER_KEYS = %w[agent_name description format generator hints name version].freeze
    SAMPLE_KEYS = %w[expected_tool_calls input key].freeze

    module_function

    # Returns Parsed(header:, samples:); samples are string-key hashes with key, input and expected_tool_calls.
    def parse(text)
      lines = split_lines(text)
      header = parse_header(lines.first.to_s)
      seen = {} # : Hash[String, Integer]
      samples = lines.drop(1).each_with_index.map do |line, index|
        parse_sample(line, index + 2, seen)
      end
      Parsed.new(header:, samples:)
    end

    # Header and samples as file text: samples sorted by key, the key always written.
    def dump(header:, samples:)
      rows = samples.map { |sample| row_for(sample) }.sort_by { |row| row["key"].to_s }
      ([ header ] + rows).map { |row| JSON.generate(ContentKey.canonical(row)) }.join("\n") << "\n"
    end

    # Path under the datasets root: <agent slug>/<name slug>.jsonl.
    def path_for(agent_name:, name:)
      path = "#{agent_name.to_s.demodulize.underscore}/#{name.to_s.parameterize(separator: '_')}.jsonl"
      raise Error, "cannot build a safe file path from agent #{agent_name.inspect} and name #{name.inspect}" unless Dataset::SOURCE_PATH_FORMAT.match?(path)

      path
    end

    def agent_slug(agent_name) = agent_name.to_s.demodulize.underscore

    def split_lines(text)
      raise Error, "file is not valid UTF-8" unless text.valid_encoding?

      lines = text.split("\n", -1)
      lines.pop if lines.last == ""
      raise Error, "file is empty" if lines.empty?

      lines
    end

    def parse_header(line)
      header = parse_json(line, 1)
      raise Error, "line 1: header must be a JSON object" unless header.is_a?(Hash)
      raise Error, "line 1: format must be #{FORMAT.inspect}" unless header["format"] == FORMAT
      raise Error, "line 1: unsupported version #{header['version'].inspect}" unless header["version"] == VERSION

      check_header_keys(header)
      header
    end

    def check_header_keys(header)
      unknown = header.keys - HEADER_KEYS
      raise Error, "line 1: unknown header key #{unknown.first}" if unknown.any?
      raise Error, "line 1: agent_name and name are required" unless header["agent_name"].present? && header["name"].present?

      check_hints(header)
    end

    def check_hints(header)
      return unless header.key?("hints")

      hints = header["hints"]
      return if hints.is_a?(Array) && hints.all? { |hint| hint.is_a?(String) && hint.strip.present? }

      raise Error, "line 1: hints must be an array of non-blank strings"
    end

    def parse_sample(line, number, seen)
      row = parse_json(line, number)
      raise Error, "line #{number}: a sample must be a JSON object" unless row.is_a?(Hash)

      unknown = row.keys - SAMPLE_KEYS
      raise Error, "line #{number}: unknown key #{unknown.first}" if unknown.any?
      raise Error, "line #{number}: input is required" if row["input"].nil?

      sample = row_for(row)
      check_key(row["key"], sample["key"].to_s, number, seen)
      sample
    end

    def check_key(given, computed, number, seen)
      raise Error, "line #{number}: key does not match the sample content" if given && given != computed
      raise Error, "line #{number}: duplicate of line #{seen[computed]}" if seen.key?(computed)

      seen[computed] = number
    end

    def row_for(sample)
      calls = sample["expected_tool_calls"] || []
      raise Error, "expected_tool_calls must be an array" unless calls.is_a?(Array)

      { "expected_tool_calls" => calls, "input" => sample["input"],
        "key" => ContentKey.call(input: sample["input"], expected_tool_calls: calls) }
    end

    def parse_json(line, number)
      JSON.parse(line)
    rescue JSON::ParserError
      raise Error, "line #{number}: not valid JSON"
    end

    private_class_method :split_lines, :parse_header, :check_header_keys, :check_hints, :parse_sample, :check_key, :row_for, :parse_json
  end
end
