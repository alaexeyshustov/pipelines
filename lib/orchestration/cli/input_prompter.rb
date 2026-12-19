module Orchestration
  module Cli
    # Asks for one initial input field on a terminal: the prompt goes to +output+ (stderr, so stdout stays for results),
    # the answer comes from +input+. It re-asks until the answer fits the field, and returns it as the raw String the
    # InitialInputCoercer casts.
    class InputPrompter
      # The input ended before the field was answered.
      class Aborted < StandardError; end

      def initialize(input:, output:)
        @input = input
        @output = output
      end

      def ask(field)
        loop do
          show_prompt(field)
          answer = read_answer.strip
          return answer if answer.empty? && blank_allowed?(field)

          value, error = check(field, answer)
          return value if value

          @output.puts(error.to_s)
        end
      end

      private

      def read_answer
        @input.gets || raise(Aborted, "input ended")
      end

      def show_prompt(field)
        choices = field.choices
        if choices.empty?
          @output.puts("#{field.name} (#{field.accepted_values})")
        else
          @output.puts(field.name)
          choices.each_with_index { |choice, index| @output.puts("  #{index + 1}) #{choice}") }
        end
      end

      # A required array without minItems may be left empty.
      def blank_allowed?(field) = field.array? && field.min_items.nil?

      # => [answer, nil] or [nil, error message]
      def check(field, answer)
        return [ nil, "#{field.name} needs an answer" ] if answer.empty?

        text = field.choices.empty? ? answer : resolve_choices(field, answer)
        _, error = field.cast(text)
        error ? [ nil, error ] : [ text, nil ]
      end

      # Turns each comma separated number into the choice it stands for.
      def resolve_choices(field, answer)
        choices = field.choices
        answer.split(",").map(&:strip).map do |token|
          token.match?(/\A\d+\z/) && token.to_i.between?(1, choices.size) ? choices.fetch(token.to_i - 1) : token
        end.join(",")
      end
    end
  end
end
