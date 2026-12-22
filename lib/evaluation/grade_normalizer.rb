module Evaluation
  class GradeNormalizer
    def self.call(value:, metric:)
      new(value:, metric:).call
    end

    def initialize(value:, metric:)
      @value = value
      @metric = metric
    end

    def call
      clamp(native_number(@value))
    end

    private

    def native_number(value)
      case value
      when RubyLLM::Probability then value.probability
      when RubyLLM::Score then score_fraction(value)
      when RubyLLM::Choice then choice_expectation(value)
      when true then 1.0
      when false then 0.0
      end
    end

    def score_fraction(score)
      top = score.levels.size - 1
      return unless top.positive?

      score.score.to_f / top
    end

    def choice_expectation(choice)
      options = @metric.levels
      return unless options.is_a?(Hash) && choice.probabilities.any?

      total = 0.0
      choice.probabilities.each do |option, probability|
        definition = options[option.to_s]
        return nil unless definition

        total += probability.to_f * option_value(definition)
      end
      total
    end

    def option_value(definition)
      return 0.0 unless definition.is_a?(Hash)

      raw = definition["value"]
      return Float(raw.to_s) unless raw.nil?

      definition["pass"] ? 1.0 : 0.0
    end

    def clamp(number)
      return unless number.is_a?(Numeric) && number.to_f.finite?

      number.to_f.clamp(0.0, 1.0)
    end
  end
end
