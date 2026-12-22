module Orchestration
  # Exposes the active run to deep executor collaborators (e.g. Heartbeat) without threading it through every call.
  class Current < ActiveSupport::CurrentAttributes
    attribute :pipeline_run
  end
end
