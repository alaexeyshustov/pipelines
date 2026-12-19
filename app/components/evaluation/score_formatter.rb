module Evaluation
  # Display helpers for normalized scores (0.0..1.0). Scores are shown as percentages, deltas in percentage points.
  module ScoreFormatter
    PLACEHOLDER = "—".freeze
    # Below this a cost gets six decimals, so a cheap sample does not read as "$0.0000".
    SMALL_COST = 0.01

    module_function

    def percent(score, digits: 0)
      return PLACEHOLDER if score.nil?

      "#{(score.to_f * 100).round(digits)}%"
    end

    def points(delta)
      return PLACEHOLDER if delta.nil?

      points = (delta.to_f * 100).round(1)
      "#{'+' if points >= 0}#{points} pts"
    end

    def cost(amount)
      return PLACEHOLDER if amount.nil?

      value = amount.to_f
      "$#{format(value.positive? && value < SMALL_COST ? '%.6f' : '%.4f', value)}"
    end

    # Milliseconds as "850 ms" below one second, otherwise seconds with one decimal ("1.2 s").
    def latency(milliseconds)
      return PLACEHOLDER if milliseconds.nil?

      rounded = milliseconds.round
      rounded < 1000 ? "#{rounded} ms" : "#{format('%.1f', milliseconds.to_f / 1000)} s"
    end

    def latency_delta(milliseconds)
      return PLACEHOLDER if milliseconds.nil?

      "#{milliseconds.negative? ? '-' : '+'}#{latency(milliseconds.abs)}"
    end

    def tokens(count)
      count.to_i.to_s.reverse.scan(/\d{1,3}/).join(",").reverse
    end
  end
end
