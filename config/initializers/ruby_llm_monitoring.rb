# ruby_llm-monitoring subscribes to every /ruby_llm/ notification and JSON-dumps
# the payload minus FILTERED_PAYLOAD_KEYS. Native RubyLLM::Evaluation events carry
# live Report/Trial objects (evaluation.ruby_llm, evaluation_trial.ruby_llm) whose
# serialization recurses without end, so filter those keys too.
# lib/ is not autoloadable while initializers run (Zeitwerk sets up later); Zeitwerk skips constants already defined.
require_relative "../../lib/telemetry/skip_workflow_events"

# EventSubscriber lives in the gem's lib/, so it is never reloaded: prepend once, here, not in to_prepare.
RubyLLM::Monitoring::EventSubscriber.prepend Telemetry::SkipWorkflowEvents

Rails.application.config.to_prepare do
  controller = RubyLLM::Monitoring::ApplicationController
  subscriber = RubyLLM::Monitoring::EventSubscriber

  extra = %i[report trial]
  unless (extra - subscriber::FILTERED_PAYLOAD_KEYS).empty?
    keys = (subscriber::FILTERED_PAYLOAD_KEYS + extra).freeze
    subscriber.send(:remove_const, :FILTERED_PAYLOAD_KEYS)
    subscriber.const_set(:FILTERED_PAYLOAD_KEYS, keys)
  end

  # The gem's controllers (app/, so reloadable) inherit from ActionController::Base (no base_controller_class in
  # 0.4.0). Both changes below are per class, so run them once for each fresh copy.
  unless controller < Authentication
    # Join the app's login (GH #255).
    controller.include Authentication

    # The engine's importmap pins scripts from ga.jspm.io. Allow that host for
    # /monitoring only, never application-wide (docs/adr/0016-content-security-policy.md).
    controller.content_security_policy do |policy|
      policy.script_src :self, "https://ga.jspm.io"
    end
  end
end
