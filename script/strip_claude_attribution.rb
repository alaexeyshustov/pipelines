# Strips Claude Code attribution lines (Co-Authored-By / Generated with Claude Code)
# from commit messages and PR bodies.
#
# Usage:
#   ruby script/strip_claude_attribution.rb <file>          # rewrite file in place
#   ruby script/strip_claude_attribution.rb                 # filter stdin -> stdout
#   ruby script/strip_claude_attribution.rb --check [file]  # exit 1 if present
module ClaudeAttribution
  PATTERNS = [
    /^[ \t]*(?:🤖[ \t]*)?Generated with \[?Claude Code\]?(?:\([^)]*\))?[ \t]*\r?\n?/i,
    /^[ \t]*Co-Authored-By:[^\n]*(?:\bClaude\b|<noreply@anthropic\.com>)[^\n]*\r?\n?/i
  ].freeze

  module_function

  def present?(text)
    PATTERNS.any? { |pattern| text.match?(pattern) }
  end

  def strip(text)
    return text unless present?(text)

    cleaned = PATTERNS.reduce(text) { |acc, pattern| acc.gsub(pattern, "") }
    cleaned = cleaned.gsub(/(?:\r?\n){3,}/, "\n\n")
    cleaned = cleaned.sub(/(?:[ \t]*\r?\n)+\z/, "\n")
    cleaned.strip.empty? ? "" : cleaned
  end

  def run(argv, stdin: $stdin, stdout: $stdout)
    check = argv.first == "--check"
    path = check ? argv[1] : argv[0]
    text = read_input(path, stdin)
    return present?(text) ? 1 : 0 if check

    write_output(path, text, strip(text), stdout)
    0
  end

  def read_input(path, stdin)
    raw = path ? File.read(path, encoding: Encoding::UTF_8) : stdin.read.to_s.force_encoding(Encoding::UTF_8)
    raw.valid_encoding? ? raw : raw.scrub
  end

  def write_output(path, original, cleaned, stdout)
    if path
      File.write(path, cleaned) if cleaned != original
    else
      stdout.write(cleaned)
    end
  end
end

exit ClaudeAttribution.run(ARGV) if __FILE__ == $PROGRAM_NAME
