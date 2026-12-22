module Evaluation
  # tokens and cost belong to the whole judgment call and sit on the first grade only so summing never double-counts.
  Grade = Data.define(:metric_name, :score, :raw, :confidence, :passed, :justification, :tokens, :cost)
end
