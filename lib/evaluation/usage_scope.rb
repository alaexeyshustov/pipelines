module Evaluation
  # RubyLLM stores the usage owner in Fiber storage, so scope it inside job #perform (not at enqueue time).
  class UsageScope
    def self.call(experiment, &)
      RubyLLM.with_owner(experiment, &)
    end
  end
end
