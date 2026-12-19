require "rails_helper"

RSpec.describe "Evaluation::Experiments" do
  describe "GET /evaluation/experiments" do
    it "returns 200" do
      get evaluation_experiments_path
      expect(response).to have_http_status(:ok)
    end

    it "lists experiments" do
      experiment = create(:evaluation_experiment)
      get evaluation_experiments_path
      expect(response.body).to include(experiment.name)
    end
  end

  describe "GET /evaluation/experiments/:id" do
    let(:experiment) { create(:evaluation_experiment) }

    it "returns 200" do
      get evaluation_experiment_path(experiment)
      expect(response).to have_http_status(:ok)
    end

    it "shows experiment name" do
      get evaluation_experiment_path(experiment)
      expect(response.body).to include(experiment.name)
    end

    it "shows the status badge" do
      get evaluation_experiment_path(experiment)
      expect(response.body).to include(experiment.status.to_s)
    end

    it "shows cost and tokens when the experiment has usage" do
      RubyLLM::ActiveRecord::Usage.create!(operation: "chat", provider: "openai", model: "gpt-5.4", status: "succeeded",
                                           input_tokens: 100, output_tokens: 50, total_cost: 0.01, owner: experiment)
      get evaluation_experiment_path(experiment)
      expect(response.body).to include("$0.0100", "100 in / 50 out")
    end

    it "shows latency, agent cost and judge cost" do
      create(:evaluation_sample, experiment: experiment, duration_ms: 850, cost: BigDecimal("0.03"))
      RubyLLM::ActiveRecord::Usage.create!(operation: "judgment", provider: "openai", model: "gpt-5.4", status: "succeeded",
                                           input_tokens: 10, output_tokens: 5, total_cost: 0.005, owner: experiment)
      get evaluation_experiment_path(experiment)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Latency p50 / p95", "850 ms", "Agent cost", "$0.0300", "Judge cost", "$0.0050",
                                       "Total LLM cost (incl. judge)")
    end

    it "shows records evaluated count" do
      get evaluation_experiment_path(experiment)
      expect(response.body).to include("Records evaluated")
    end

    it "shows Metrics section" do
      get evaluation_experiment_path(experiment)
      expect(response.body).to include("Metrics")
    end

    context "when metrics exist for the agent" do
      before do
        create(:evaluation_metric, agent_name: experiment.prompt.name, name: "Accuracy", description: "Correct output")
      end

      it "lists the metric name" do
        get evaluation_experiment_path(experiment)
        expect(response.body).to include("Accuracy")
      end

      it "shows 'no results' when no eval results exist" do
        get evaluation_experiment_path(experiment)
        expect(response.body).to include("no results")
      end

        it "shows the average metric score" do
          dataset_sample = create(:evaluation_dataset_sample, dataset: experiment.dataset)
          sample = create(:evaluation_sample, experiment: experiment, dataset_sample: dataset_sample)
          eval_result = Evaluation::EvaluationResult.create!(
            experiment: experiment, dataset_sample: dataset_sample,
            sample: sample, evaluator_class: "Evaluation::Grader", score: 0.8, passed: true
          )
          Evaluation::Justification.create!(evaluation_result: eval_result, metric_name: "Accuracy", justification: "Good")
          get evaluation_experiment_path(experiment)
          expect(response.body).to include("80%")
        end

        it "shows overall average" do
          dataset_sample = create(:evaluation_dataset_sample, dataset: experiment.dataset)
          sample = create(:evaluation_sample, experiment: experiment, dataset_sample: dataset_sample)
          eval_result = Evaluation::EvaluationResult.create!(
            experiment: experiment, dataset_sample: dataset_sample,
            sample: sample, evaluator_class: "Evaluation::Grader", score: 0.8, passed: true
          )
          Evaluation::Justification.create!(evaluation_result: eval_result, metric_name: "Accuracy", justification: "Good")
          get evaluation_experiment_path(experiment)
          expect(response.body).to include("Weighted grade", "Pass rate", "100.0%")
        end
      end
    end

  describe "POST /evaluation/experiments/:id/improve" do
    let(:experiment) { create(:evaluation_experiment) }
    let(:new_prompt) { build(:orchestration_prompt) }

    before do
      allow(Evaluation::PromptImprover).to receive(:call).and_return(new_prompt)
    end

    it "redirects to show with notice" do
      post improve_evaluation_experiment_path(experiment)
      expect(response).to redirect_to(evaluation_experiment_path(experiment))
      expect(flash[:notice]).to be_present
    end

    it "calls PromptImprover" do
      post improve_evaluation_experiment_path(experiment)
      expect(Evaluation::PromptImprover).to have_received(:call).with(experiment: experiment)
    end

    context "when PromptImprover raises an error" do
      before do
        allow(Evaluation::PromptImprover).to receive(:call)
          .and_raise(Evaluation::PromptImprover::Error, "LLM call failed")
      end

      it "redirects with alert" do
        post improve_evaluation_experiment_path(experiment)
        expect(response).to redirect_to(evaluation_experiment_path(experiment))
        expect(flash[:alert]).to include("Prompt improvement failed")
      end
    end
  end

  describe "GET /evaluation/experiments/:id (activation)" do
    let(:prompt) { create(:orchestration_prompt, name: "ShowAgent") }

    it "offers Activate for a completed experiment whose prompt is not active" do
      experiment = create(:evaluation_experiment, status: :completed, prompt: prompt)
      get evaluation_experiment_path(experiment)
      expect(response.body).to include(activate_evaluation_experiment_path(experiment))
    end

    it "does not offer Activate for a pending experiment" do
      experiment = create(:evaluation_experiment, status: :pending, prompt: prompt)
      get evaluation_experiment_path(experiment)
      expect(response.body).not_to include(activate_evaluation_experiment_path(experiment))
    end

    it "marks an active prompt and does not offer Activate again" do
      prompt.activate!
      experiment = create(:evaluation_experiment, status: :completed, prompt: prompt)
      get evaluation_experiment_path(experiment)
      expect(response.body).to include("Active")
      expect(response.body).not_to include(activate_evaluation_experiment_path(experiment))
    end

    it "hides the Prompt vs Active diff when the experiment's prompt is the active one" do
      prompt.activate!
      experiment = create(:evaluation_experiment, status: :completed, prompt: prompt)
      get evaluation_experiment_path(experiment)
      expect(Nokogiri::HTML(response.body).css("[data-diff]")).to be_empty
    end

    it "diffs against the 'Agent default' when no version is active" do
      experiment = create(:evaluation_experiment, status: :completed, prompt: prompt)
      get evaluation_experiment_path(experiment)
      expect(response.body).to include("Agent default")
      expect(Nokogiri::HTML(response.body).css("[data-diff]").size).to eq(1)
    end

    it "diffs against the active version's label when another version is active" do
      create(:orchestration_prompt, :active, name: "ShowAgent", version: 1, system_prompt: "live text")
      prompt.update_columns(version: 2)
      experiment = create(:evaluation_experiment, status: :completed, prompt: prompt)
      get evaluation_experiment_path(experiment)
      expect(response.body).not_to include("Agent default")
      expect(response.body).to include("live text")
    end
  end

  describe "GET /evaluation/experiments/:id/compare/:candidate_id" do
    let(:baseline) { create(:evaluation_experiment, status: :completed) }
    let(:prompt) { baseline.prompt }

    context "when candidate is completed" do
      let(:candidate) { create(:evaluation_experiment, status: :completed, prompt: prompt) }

      before do
        allow(Evaluation::Comparison).to receive(:call).and_return(
          Evaluation::Comparison::ComparisonResult.new(
            baseline_score: 0.6,
            candidate_score: 0.8,
            baseline_metrics: { "clarity" => 0.6 },
            candidate_metrics: { "clarity" => 0.8 },
            metric_deltas: { "clarity" => 0.2 },
            overall_delta: 0.2
          )
        )
      end

      it "returns 200" do
        get compare_evaluation_experiment_path(baseline, candidate_id: candidate.id)
        expect(response).to have_http_status(:ok)
      end

      it "renders comparison component" do
        get compare_evaluation_experiment_path(baseline, candidate_id: candidate.id)
        expect(response.body).to include("clarity")
      end

      it "shows both experiments' latency, the delta and the agent cost" do
        create(:evaluation_sample, experiment: baseline, duration_ms: 850, cost: BigDecimal("0.03"))
        create(:evaluation_sample, experiment: candidate, duration_ms: 1200, cost: BigDecimal("0.05"))
        get compare_evaluation_experiment_path(baseline, candidate_id: candidate.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("850 ms", "1.2 s", "+350 ms", "$0.0300", "$0.0500")
      end

      it "renders placeholders when neither experiment has measurements" do
        get compare_evaluation_experiment_path(baseline, candidate_id: candidate.id)
        placeholder = Evaluation::ScoreFormatter::PLACEHOLDER
        expect(response.body.scan(placeholder).size).to be >= 5 # latency x2, latency delta, agent cost x2
        label = Nokogiri::HTML(response.body).css("div").find { |node| node.text.strip == "Latency p50 / p95" }
        expect(label.parent.text.scan(placeholder).size).to eq(3)
      end
    end

    context "when candidate is completed and the candidate prompt differs from the active one" do
      let(:candidate) { create(:evaluation_experiment, status: :completed, prompt: prompt) }

      before do
        allow(Evaluation::Comparison).to receive(:call).and_return(
          Evaluation::Comparison::ComparisonResult.new(
            baseline_score: 0.6, candidate_score: 0.8, baseline_metrics: {}, candidate_metrics: {},
            metric_deltas: {}, overall_delta: 0.2
          )
        )
      end

      it "adds a second diff of the candidate against 'Agent default' when nothing is active" do
        get compare_evaluation_experiment_path(baseline, candidate_id: candidate.id)
        expect(response.body).to include("Agent default")
        expect(Nokogiri::HTML(response.body).css("[data-diff]").size).to eq(2)
      end

      it "diffs the candidate against the active version when one exists" do
        create(:orchestration_prompt, :active, name: prompt.name, version: 0, system_prompt: "live text")
        get compare_evaluation_experiment_path(baseline, candidate_id: candidate.id)
        expect(response.body).not_to include("Agent default")
        expect(response.body).to include("live text")
        expect(Nokogiri::HTML(response.body).css("[data-diff]").size).to eq(2)
      end
    end

    context "when candidate is pending" do
      let(:candidate) { create(:evaluation_experiment, status: :pending, prompt: prompt) }

      it "returns 200 with loading state" do
        get compare_evaluation_experiment_path(baseline, candidate_id: candidate.id)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("pending")
      end
    end
  end

  describe "POST /evaluation/experiments/:id/activate" do
    context "when the experiment is completed" do
      let(:experiment) { create(:evaluation_experiment, status: :completed) }

      it "redirects to show with notice" do
        post activate_evaluation_experiment_path(experiment)
        expect(response).to redirect_to(evaluation_experiment_path(experiment))
        expect(flash[:notice]).to be_present
      end

      it "marks the prompt as the active version" do
        post activate_evaluation_experiment_path(experiment)
        expect(experiment.prompt.reload).to have_attributes(active: true, activated_at: be_present)
      end

      it "deactivates the previously active version of the same agent" do
        old = create(:orchestration_prompt, :active, name: experiment.prompt.name, version: 1)
        experiment.prompt.update_columns(version: 2)

        post activate_evaluation_experiment_path(experiment)

        expect(old.reload.active).to be(false)
        expect(Evaluation::Prompt.where(name: old.name, active: true)).to contain_exactly(experiment.prompt)
      end
    end

    %i[pending running failed].each do |status|
      context "when the experiment is #{status}" do
        let(:experiment) { create(:evaluation_experiment, status: status) }

        it "refuses with an alert and leaves the prompt inactive" do
          post activate_evaluation_experiment_path(experiment)
          expect(response).to redirect_to(evaluation_experiment_path(experiment))
          expect(flash[:alert]).to be_present
          expect(experiment.prompt.reload.active).to be(false)
        end
      end
    end
  end

  describe "GET /evaluation/experiments/new" do
    it "returns 200" do
      get new_evaluation_experiment_path
      expect(response).to have_http_status(:ok)
    end

    it "renders the step nav with 'Agent & Prompt' label" do
      get new_evaluation_experiment_path
      expect(response.body).to include("Agent")
    end

    it "accepts a step param and still returns 200" do
      get new_evaluation_experiment_path(step: 2)
      expect(response).to have_http_status(:ok)
    end

    it "creates a wizard draft and stores token in session" do
      get new_evaluation_experiment_path
      expect(session[:wizard_token]).to be_present
    end
  end

  describe "POST /evaluation/experiments" do
    it "redirects to step 2 after step 1 submission" do
      post evaluation_experiments_path, params: {
        current_step: 1,
        wizard: { agent_name: "Emails::ClassifyAgent", experiment_name: "My Exp", prompt_id: "" }
      }
      expect(response).to redirect_to(new_evaluation_experiment_path(step: 2))
    end

    it "persists agent_name in draft payload" do
      post evaluation_experiments_path, params: {
        current_step: 1,
        wizard: { agent_name: "Emails::ClassifyAgent", experiment_name: "My Exp", prompt_id: "" }
      }
      token = session[:wizard_token]
      draft = Evaluation::WizardDraft.find_by(session_token: token)
      expect(draft.payload["agent_name"]).to eq("Emails::ClassifyAgent")
    end

    it "redirects to step 3 after step 2 (no agent in draft)" do
      post evaluation_experiments_path, params: { current_step: 2 }
      expect(response).to redirect_to(new_evaluation_experiment_path(step: 3))
    end

    context "when submitting step 4 (final review)" do
      let!(:dataset) { create(:evaluation_dataset) }
      let!(:prompt)  { create(:orchestration_prompt) }

      before do
        create(:evaluation_metric, agent_name: prompt.name, active: true)
      end

      def navigate_to_step4(prompt:, dataset:)
        post evaluation_experiments_path, params: { current_step: 1, wizard: { agent_name: prompt.name, experiment_name: "Eval Exp", prompt_id: prompt.id.to_s } }
        post evaluation_experiments_path, params: { current_step: 2 }
        post evaluation_experiments_path, params: { current_step: 3, wizard: { dataset_id: dataset.id.to_s } }
      end

      it "creates an experiment and redirects to show page" do
        navigate_to_step4(prompt: prompt, dataset: dataset)
        expect {
          post evaluation_experiments_path, params: { current_step: 4 }
        }.to change(Evaluation::Experiment, :count).by(1)
        expect(response).to redirect_to(evaluation_experiment_path(Evaluation::Experiment.last))
      end

      it "enqueues Evaluation::ExperimentJob on completion" do
        navigate_to_step4(prompt: prompt, dataset: dataset)
        expect { post evaluation_experiments_path, params: { current_step: 4 } }
          .to have_enqueued_job(Evaluation::ExperimentJob).once
      end

      it "clears wizard_token from session on completion" do
        navigate_to_step4(prompt: prompt, dataset: dataset)
        post evaluation_experiments_path, params: { current_step: 4 }
        expect(session[:wizard_token]).to be_nil
      end
    end

    context "when metrics are deactivated between step 2 and step 4 (race condition)" do
      let!(:dataset) { create(:evaluation_dataset) }
      let!(:prompt)  { create(:orchestration_prompt) }

      before { allow(Evaluation::ExperimentJob).to receive(:perform_later) }

      it "re-renders with unprocessable_content instead of raising 500" do
        metric = create(:evaluation_metric, agent_name: prompt.name, active: true)
        post evaluation_experiments_path, params: { current_step: 1, wizard: { agent_name: prompt.name, experiment_name: "Race", prompt_id: prompt.id.to_s } }
        post evaluation_experiments_path, params: { current_step: 2 }
        post evaluation_experiments_path, params: { current_step: 3, wizard: { dataset_id: dataset.id.to_s } }
        metric.update!(active: false)
        post evaluation_experiments_path, params: { current_step: 4 }
        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    context "when posting step 2 with no active metrics for the agent" do
      let!(:prompt) { create(:orchestration_prompt) }

      it "re-renders step 2 with unprocessable_entity status" do
        post evaluation_experiments_path, params: {
          current_step: 1, wizard: { agent_name: prompt.name, experiment_name: "Eval", prompt_id: prompt.id.to_s }
        }
        post evaluation_experiments_path, params: { current_step: 2 }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "does not advance the draft past step 2" do
        post evaluation_experiments_path, params: {
          current_step: 1, wizard: { agent_name: prompt.name, experiment_name: "Eval", prompt_id: prompt.id.to_s }
        }
        post evaluation_experiments_path, params: { current_step: 2 }
        token = session[:wizard_token]
        draft = Evaluation::WizardDraft.find_by(session_token: token)
        expect(draft.step).to eq(2)
      end
    end
  end

  describe "GET /evaluation/experiments/:id/status_frame" do
    let!(:experiment) { create(:evaluation_experiment) }

    it "returns 200" do
      get status_frame_evaluation_experiment_path(experiment)
      expect(response).to have_http_status(:ok)
    end

    it "renders the status badge partial" do
      get status_frame_evaluation_experiment_path(experiment)
      expect(response.body).to include(experiment.status.to_s)
    end
  end

  describe "GET /evaluation/experiments/:id/metrics/:metric_name" do
    let(:experiment) { create(:evaluation_experiment) }
    let(:metric_name) { "Accuracy" }

    it "returns 200" do
      get metric_results_evaluation_experiment_path(experiment, metric_name: metric_name)
      expect(response).to have_http_status(:ok)
    end

    it "shows the metric name as title" do
      get metric_results_evaluation_experiment_path(experiment, metric_name: metric_name)
      expect(response.body).to include(metric_name)
    end

    it "shows empty state when no results" do
      get metric_results_evaluation_experiment_path(experiment, metric_name: metric_name)
      expect(response.body).to include("No evaluation results")
    end

    context "when evaluation results exist for the metric" do
      let!(:sample) do
        ds = create(:evaluation_dataset_sample, dataset: experiment.dataset)
        create(:evaluation_sample, experiment: experiment, dataset_sample: ds, output: "Predicted text")
      end
      let!(:eval_result) do
        Evaluation::EvaluationResult.create!(
          experiment: experiment, dataset_sample: sample.dataset_sample,
          sample: sample, evaluator_class: "Evaluation::Grader", score: 0.7, passed: false, confidence: 0.6,
          raw: { "type" => "choice", "choice" => "ok" }
        )
      end

      before do
        Evaluation::Justification.create!(
          evaluation_result: eval_result, metric_name: metric_name,
          justification: "Partially correct response."
        )
      end

      it "shows the score" do
        get metric_results_evaluation_experiment_path(experiment, metric_name: metric_name)
        expect(response.body).to include("70.0%", "failed", "confidence 60%")
      end

      it "shows the agent output" do
        get metric_results_evaluation_experiment_path(experiment, metric_name: metric_name)
        expect(response.body).to include("Predicted text")
      end

      it "shows the justification" do
        get metric_results_evaluation_experiment_path(experiment, metric_name: metric_name)
        expect(response.body).to include("Partially correct response.")
      end

      it "does not include results for other metrics" do
        Evaluation::Justification.create!(
          evaluation_result: eval_result, metric_name: "Other metric",
          justification: "Other justification."
        )
        get metric_results_evaluation_experiment_path(experiment, metric_name: metric_name)
        expect(response.body).not_to include("Other justification.")
      end
    end
  end

  describe "GET /evaluation/experiments/prompt_content" do
    let!(:prompt) do
      create(:orchestration_prompt, system_prompt: "You are helpful.", user_prompt: "{{input}}")
    end

    it "returns 200 with the prompt fields as JSON" do
      get prompt_content_evaluation_experiments_path, params: { prompt_id: prompt.id }
      expect(response).to have_http_status(:ok)
      data = response.parsed_body
      expect(data["system_prompt"]).to eq("You are helpful.")
      expect(data["user_prompt"]).to eq("{{input}}")
    end

    it "returns 404 when prompt_id is not found" do
      get prompt_content_evaluation_experiments_path, params: { prompt_id: 9_999_999 }
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /evaluation/experiments/fork_prompt" do
    let!(:based_on) do
      create(:orchestration_prompt, name: "Emails::ClassifyAgent",
             system_prompt: "Classify this.", user_prompt: "{{input}}")
    end

    it "creates a new prompt version" do
      expect {
        post fork_prompt_evaluation_experiments_path,
             params: { based_on_prompt_id: based_on.id,
                       system_prompt: "Updated.", user_prompt: "{{input}}" },
             as: :json
      }.to change(Evaluation::Prompt, :count).by(1)
    end

    it "enqueues PromptAutoEvalJob for the forked prompt" do
      expect {
        post fork_prompt_evaluation_experiments_path,
             params: { based_on_prompt_id: based_on.id,
                       system_prompt: "Updated.", user_prompt: "{{input}}" },
             as: :json
      }.to(have_enqueued_job(Evaluation::PromptAutoEvalJob).with { |prompt_id:| expect(prompt_id).to eq(Evaluation::Prompt.last.id) })
    end

    it "records the fork origin with its source prompt" do
      post fork_prompt_evaluation_experiments_path,
           params: { based_on_prompt_id: based_on.id, system_prompt: "Updated.", user_prompt: "{{input}}" },
           as: :json
      expect(Evaluation::Prompt.last.origin).to eq(
        Evaluation::Prompt::Origin.new(kind: "fork", source_prompt_id: based_on.id, source_experiment_id: nil)
      )
    end

    it "returns the new prompt id and version" do
      post fork_prompt_evaluation_experiments_path,
           params: { based_on_prompt_id: based_on.id,
                     system_prompt: "Updated.", user_prompt: "{{input}}" },
           as: :json
      data = response.parsed_body
      expect(response).to have_http_status(:ok)
      expect(data["id"]).to be_present
      expect(data["version"]).to be > based_on.version
    end

    it "uses the edited system_prompt" do
      post fork_prompt_evaluation_experiments_path,
           params: { based_on_prompt_id: based_on.id,
                     system_prompt: "Edited system.", user_prompt: "{{input}}" },
           as: :json
      expect(Evaluation::Prompt.last.system_prompt).to eq("Edited system.")
    end

    it "preserves the agent name from the base prompt" do
      post fork_prompt_evaluation_experiments_path,
           params: { based_on_prompt_id: based_on.id, user_prompt: "{{input}}" },
           as: :json
      expect(Evaluation::Prompt.last.name).to eq("Emails::ClassifyAgent")
    end

    context "when based_on_prompt_id is not found" do
      it "returns 422 and does not create a prompt" do
        expect {
          post fork_prompt_evaluation_experiments_path,
               params: { based_on_prompt_id: 9_999_999 },
               as: :json
        }.not_to change(Evaluation::Prompt, :count)
        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end

  describe "GET /evaluation/experiments/prompt_versions" do
    let!(:prompt) { create(:orchestration_prompt, name: "classify_agent") }

    it "returns 200 with JSON array" do
      get prompt_versions_evaluation_experiments_path, params: { agent_name: "classify_agent" }
      expect(response).to have_http_status(:ok)
      data = response.parsed_body
      expect(data).to be_an(Array)
      expect(data.first["id"]).to eq(prompt.id)
    end

    it "returns empty array for unknown agent" do
      get prompt_versions_evaluation_experiments_path, params: { agent_name: "unknown_agent" }
      expect(response.parsed_body).to eq([])
    end

    it "reports active: false for an inactive version" do
      get prompt_versions_evaluation_experiments_path, params: { agent_name: "classify_agent" }
      expect(response.parsed_body.first["active"]).to be(false)
    end

    it "reports active: true from the column for the active version" do
      prompt.activate!
      get prompt_versions_evaluation_experiments_path, params: { agent_name: "classify_agent" }
      expect(response.parsed_body.first).to include("id" => prompt.id, "active" => true)
    end

    it "ignores a legacy metadata flag" do
      prompt.update_column(:metadata, '{"active":true}')
      get prompt_versions_evaluation_experiments_path, params: { agent_name: "classify_agent" }
      expect(response.parsed_body.first["active"]).to be(false)
    end

    it "does not raise on non-JSON metadata" do
      prompt.update_column(:metadata, "not json")
      get prompt_versions_evaluation_experiments_path, params: { agent_name: "classify_agent" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.first["active"]).to be(false)
    end
  end

  describe "DELETE /evaluation/experiments/:id" do
    context "when the experiment is completed" do
      let!(:experiment) { create(:evaluation_experiment, status: :completed) }

      it "destroys the experiment" do
        expect {
          delete evaluation_experiment_path(experiment)
        }.to change(Evaluation::Experiment, :count).by(-1)
      end

      it "redirects to the experiments index with a notice" do
        delete evaluation_experiment_path(experiment)
        expect(response).to redirect_to(evaluation_experiments_path)
        expect(flash[:notice]).to be_present
      end
    end

    context "when the experiment is completed and has associated samples and results" do
      let!(:experiment) { create(:evaluation_experiment, status: :completed) }
      let!(:sample) do
        ds = create(:evaluation_dataset_sample, dataset: experiment.dataset)
        create(:evaluation_sample, experiment: experiment, dataset_sample: ds)
      end

      before do
        Evaluation::EvaluationResult.create!(
          experiment: experiment, dataset_sample: sample.dataset_sample,
          sample: sample, evaluator_class: "Evaluation::Grader", score: 0.8, passed: true
        )
      end

      it "destroys the experiment along with its samples and results" do
        expect {
          delete evaluation_experiment_path(experiment)
        }.to change(Evaluation::Experiment, :count).by(-1)
          .and change(Evaluation::Sample, :count).by(-1)
          .and change(Evaluation::EvaluationResult, :count).by(-1)
      end
    end

    context "when the experiment is pending" do
      let!(:experiment) { create(:evaluation_experiment, status: :pending) }

      it "does not destroy the experiment" do
        expect {
          delete evaluation_experiment_path(experiment)
        }.not_to change(Evaluation::Experiment, :count)
      end

      it "redirects to the index with an alert" do
        delete evaluation_experiment_path(experiment)
        expect(response).to redirect_to(evaluation_experiments_path)
        expect(flash[:alert]).to be_present
      end
    end

    context "when the experiment is in progress" do
      let!(:experiment) { create(:evaluation_experiment, status: :running) }

      it "does not destroy the experiment" do
        expect {
          delete evaluation_experiment_path(experiment)
        }.not_to change(Evaluation::Experiment, :count)
      end

      it "redirects to the index with an alert" do
        delete evaluation_experiment_path(experiment)
        expect(response).to redirect_to(evaluation_experiments_path)
        expect(flash[:alert]).to be_present
      end
    end
  end

  describe "POST /evaluation/experiments/snapshot_agent_prompt" do
    let(:agent) { create(:orchestration_agent, name: "Emails::ClassifyAgent", prompt: "You are a classifier.") }

    before { agent }

    it "enqueues PromptAutoEvalJob for the snapshot prompt" do
      expect {
        post snapshot_agent_prompt_evaluation_experiments_path,
             params: { agent_name: "Emails::ClassifyAgent" },
             as: :json
      }.to(have_enqueued_job(Evaluation::PromptAutoEvalJob).with { |prompt_id:| expect(prompt_id).to eq(Evaluation::Prompt.last.id) })
    end

    it "records the snapshot origin" do
      post snapshot_agent_prompt_evaluation_experiments_path,
           params: { agent_name: "Emails::ClassifyAgent" },
           as: :json
      expect(Evaluation::Prompt.last.origin).to eq(
        Evaluation::Prompt::Origin.new(kind: "snapshot", source_prompt_id: nil, source_experiment_id: nil)
      )
    end

    it "creates a new evaluation prompt" do
      expect {
        post snapshot_agent_prompt_evaluation_experiments_path,
             params: { agent_name: "Emails::ClassifyAgent" },
             as: :json
      }.to change(Evaluation::Prompt, :count).by(1)

      expect(response).to have_http_status(:ok)
    end

    it "returns the prompt id and version" do
      post snapshot_agent_prompt_evaluation_experiments_path,
           params: { agent_name: "Emails::ClassifyAgent" },
           as: :json

      data = response.parsed_body
      expect(response).to have_http_status(:ok)
      expect(data["id"]).to eq(Evaluation::Prompt.last.id)
      expect(data["version"]).to be_present
    end

    it "stores the agent prompt as system_prompt" do
      post snapshot_agent_prompt_evaluation_experiments_path,
           params: { agent_name: "Emails::ClassifyAgent" },
           as: :json

      prompt = Evaluation::Prompt.last
      expect(prompt.name).to eq("Emails::ClassifyAgent")
      expect(prompt.system_prompt).to eq("You are a classifier.")
    end

    it "sets the default user_prompt template" do
      post snapshot_agent_prompt_evaluation_experiments_path,
           params: { agent_name: "Emails::ClassifyAgent" },
           as: :json

      expect(Evaluation::Prompt.last.user_prompt).to eq("{{input}}")
    end

    context "when agent has no prompt" do
      let(:empty_agent) { create(:orchestration_agent, name: "EmptyAgent", prompt: nil) }

      before { empty_agent }

      it "returns 422 and does not create a prompt" do
        expect {
          post snapshot_agent_prompt_evaluation_experiments_path,
               params: { agent_name: "EmptyAgent" },
               as: :json
        }.not_to change(Evaluation::Prompt, :count)

        expect(response).to have_http_status(:unprocessable_content)
      end
    end

    context "when agent does not exist" do
      it "returns 422" do
        post snapshot_agent_prompt_evaluation_experiments_path,
             params: { agent_name: "NonExistent" },
             as: :json

        expect(response).to have_http_status(:unprocessable_content)
      end
    end
  end
end
