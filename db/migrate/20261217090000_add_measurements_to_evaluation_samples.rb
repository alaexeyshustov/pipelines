# GH #403: per-sample agent measurements. Plain numbers, no pass/fail: duration in ms, non-cached input and output
# tokens, and the agent's cost (nil when the model has no registry price). Samples stored before this stay nil.
class AddMeasurementsToEvaluationSamples < ActiveRecord::Migration[8.1]
  def change
    add_column :evaluation_samples, :duration_ms, :integer
    add_column :evaluation_samples, :input_tokens, :integer
    add_column :evaluation_samples, :output_tokens, :integer
    add_column :evaluation_samples, :cost, :decimal, precision: 16, scale: 10
  end
end
