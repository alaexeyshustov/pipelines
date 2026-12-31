require "rails_helper"

RSpec.describe "Evaluation::Datasets" do
  include ActiveSupport::Testing::TimeHelpers

  describe "resync (removed)" do
    it "has no POST /evaluation/datasets/:id/resync route" do
      expect { Rails.application.routes.recognize_path("/evaluation/datasets/1/resync", method: :post) }
        .to raise_error(ActionController::RoutingError)
    end

    it "has no resync_evaluation_dataset_path helper" do
      expect(Rails.application.routes.url_helpers).not_to respond_to(:resync_evaluation_dataset_path)
    end

    it "answers 404 to a POST to the old URL" do
      post "/evaluation/datasets/#{create(:evaluation_dataset).id}/resync", params: { count: 5 }

      expect(response).to have_http_status(:not_found)
    end

    it "leaves the controller without a resync action" do
      expect(Evaluation::DatasetsController.action_methods).not_to include("resync")
    end
  end

  describe "POST /evaluation/datasets/generate" do
    it "enqueues a SyntheticDatasetJob with the given params" do
      expect {
        post generate_evaluation_datasets_path,
             params: { draft_token: "tok123", agent_name: "Emails::ClassifyAgent",
                       dataset_name: "Test dataset", count: 5, hints: "Focus on edge cases" }
      }.to have_enqueued_job(Evaluation::SyntheticDatasetJob).with(
        hash_including(agent_name: "Emails::ClassifyAgent", draft_token: "tok123",
                       dataset_name: "Test dataset")
      )
    end

    it "returns a turbo_stream response" do
      post generate_evaluation_datasets_path, params: { agent_name: "Agent", dataset_name: "DS", count: 3 }
      expect(response.media_type).to include("turbo-stream")
    end

    context "when the job raises an error" do
      before do
        allow(Evaluation::SyntheticDatasetJob).to receive(:perform_later).and_raise(StandardError, "boom")
      end

      it "returns unprocessable_entity status" do
        post generate_evaluation_datasets_path, params: { agent_name: "Agent", dataset_name: "DS", count: 3 }
        expect(response).to have_http_status(:unprocessable_content)
      end

      it "renders a turbo_stream error message" do
        post generate_evaluation_datasets_path, params: { agent_name: "Agent", dataset_name: "DS", count: 3 }
        expect(response.body).to include("boom")
      end
    end
  end

  describe "POST /evaluation/datasets/generate with structured hints" do
    include ActiveJob::TestHelper

    { "an array" => [ "x" ], "a hash" => { a: "x" } }.each do |label, hints|
      it "responds 200 and enqueues the job when hints is #{label}" do
        expect {
          post generate_evaluation_datasets_path,
               params: { draft_token: "t", agent_name: "Agent", dataset_name: "DS", count: 3, hints: hints }
        }.to have_enqueued_job(Evaluation::SyntheticDatasetJob)

        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "routes" do
    def recognize(path, method) = Rails.application.routes.recognize_path(path, method: method)

    it "routes the index, the show and the member quality action", :aggregate_failures do
      expect(recognize("/evaluation/datasets", :get)).to include(controller: "evaluation/datasets", action: "index")
      expect(recognize("/evaluation/datasets/3", :get)).to include(controller: "evaluation/datasets", action: "show", id: "3")
      expect(recognize("/evaluation/datasets/3/quality", :post)).to include(controller: "evaluation/datasets", action: "quality", id: "3")
    end

    it "keeps the generate collection route" do
      expect(recognize("/evaluation/datasets/generate", :post)).to include(controller: "evaluation/datasets", action: "generate")
    end
  end

  describe "GET /evaluation/datasets" do
    let(:computed_at) { Time.zone.local(2026, 12, 29, 10, 30) }

    let!(:never) { create(:evaluation_dataset, name: "Never", agent_name: "Emails::ClassifyAgent") }
    let!(:fresh) { create(:evaluation_dataset, name: "Fresh", source: "file") }
    let!(:stale) { create(:evaluation_dataset, name: "Stale") }

    def compute!(dataset)
      Prosopite.pause do
        dataset.update!(quality_report: { "version" => 1 }, quality_computed_at: computed_at,
                        quality_samples_digest: dataset.samples_digest)
      end
    end

    before do
      [ never, fresh, stale ].each { |dataset| create(:evaluation_dataset_sample, dataset: dataset) }
      create(:evaluation_dataset_sample, dataset: never, input: { "email" => "retired" }, retired_at: Time.current)
      compute!(fresh)
      compute!(stale)
      create(:evaluation_dataset_sample, dataset: stale, input: { "email" => "added later" })
      get evaluation_datasets_path
    end

    it "lists name, agent, source and the computed time", :aggregate_failures do
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Never", "Emails::ClassifyAgent", "Fresh", "file", "2026-12-29")
    end

    it "labels one dataset not computed and one stale", :aggregate_failures do
      expect(response.body.scan("Not computed").size).to eq(1)
      expect(response.body.scan("Stale (computed").size).to eq(1)
    end

    it "runs the same number of queries for two datasets as for six" do
      count_queries = lambda do
        n = 0
        counter = ->(*, payload) { n += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get evaluation_datasets_path }
        n
      end
      2.times { compute!(create(:evaluation_dataset_sample, dataset: create(:evaluation_dataset)).dataset) }
      with_two = count_queries.call
      4.times { compute!(create(:evaluation_dataset_sample, dataset: create(:evaluation_dataset)).dataset) }

      expect(count_queries.call).to eq(with_two)
    end

    it "renders an empty list" do
      get evaluation_datasets_path
      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /evaluation/datasets/:id" do
    let(:dataset) { create(:evaluation_dataset, name: "Gate cases") }
    let(:computed_at) { Time.zone.local(2026, 12, 29, 10, 30) }
    let(:report) do
      { "version" => 1, "sample_count" => 1,
        "validity" => { "status" => "checked", "valid" => 1, "total" => 1, "invalid" => [] },
        "duplicates" => { "exact" => [], "conflicting" => [], "cross_dataset" => nil },
        "discrimination" => { "status" => "insufficient", "experiments" => 0, "variants" => 0,
                              "labels" => { "always_pass" => [], "always_fail" => [], "mixed" => [], "ungraded" => [ 1 ] },
                              "inconsistent" => [] } }
    end

    before { create(:evaluation_dataset_sample, dataset: dataset) }

    it "shows a never-computed dataset with a Recompute button", :aggregate_failures do
      get evaluation_dataset_path(dataset)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Gate cases", "Not computed", "Recompute")
    end

    it "renders the stored report sections and computed time", :aggregate_failures do
      dataset.update!(quality_report: report, quality_computed_at: computed_at, quality_samples_digest: dataset.samples_digest)

      get evaluation_dataset_path(dataset)

      expect(response.body).to include("Validity", "Duplicates", "Discrimination", "2026-12-29")
      expect(response.body).not_to include("Stale")
    end

    it "marks a report whose samples changed as stale" do
      dataset.update!(quality_report: report, quality_computed_at: computed_at, quality_samples_digest: dataset.samples_digest)
      create(:evaluation_dataset_sample, dataset: dataset, input: { "email" => "added later" })

      get evaluation_dataset_path(dataset)

      expect(response.body).to include("Stale")
    end

    it "counts the dataset's experiments created since the report was computed", :aggregate_failures do
      dataset.update!(quality_report: report, quality_computed_at: computed_at, quality_samples_digest: dataset.samples_digest)
      create(:evaluation_experiment, dataset: dataset, created_at: computed_at - 1.day)
      create(:evaluation_experiment, dataset: dataset, created_at: computed_at + 1.hour)
      create(:evaluation_experiment, dataset: dataset, created_at: computed_at + 2.hours)
      create(:evaluation_experiment, created_at: computed_at + 2.hours)

      get evaluation_dataset_path(dataset)

      expect(response.body).to include("2 experiments since computed")
    end

    it "tolerates a report from an older shape" do
      dataset.update!(quality_report: { "sample_count" => 1 }, quality_computed_at: computed_at, quality_samples_digest: "old")

      get evaluation_dataset_path(dataset)

      expect(response).to have_http_status(:ok)
    end

    it "answers 404 for an unknown id" do
      get evaluation_dataset_path(id: 0)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "POST /evaluation/datasets/:id/quality" do
    let(:dataset) { create(:evaluation_dataset) }

    it "enqueues a DatasetQualityJob for the dataset" do
      expect { post quality_evaluation_dataset_path(dataset) }
        .to have_enqueued_job(Evaluation::DatasetQualityJob).with(dataset.id).once
    end

    it "redirects to the dataset page with a notice", :aggregate_failures do
      post quality_evaluation_dataset_path(dataset)

      expect(response).to redirect_to(evaluation_dataset_path(dataset))
      expect(flash[:notice]).to eq("Quality check queued.")
    end

    it "records the request time on the dataset" do
      now = Time.zone.local(2026, 12, 30, 12, 0)
      travel_to(now) { post quality_evaluation_dataset_path(dataset) }

      expect(dataset.reload.quality_requested_at).to eq(now)
    end

    it "does not enqueue a second job while one is queued", :aggregate_failures do
      post quality_evaluation_dataset_path(dataset)

      expect { post quality_evaluation_dataset_path(dataset) }.not_to have_enqueued_job(Evaluation::DatasetQualityJob)
      expect(response).to redirect_to(evaluation_dataset_path(dataset))
      expect(flash[:notice]).to eq("Quality check already queued.")
    end

    it "enqueues again once a stale request marker is older than 15 minutes" do
      dataset.update!(quality_requested_at: 20.minutes.ago)

      expect { post quality_evaluation_dataset_path(dataset) }.to have_enqueued_job(Evaluation::DatasetQualityJob)
    end

    it "guards each dataset separately" do
      post quality_evaluation_dataset_path(dataset)
      other = create(:evaluation_dataset)

      expect { post quality_evaluation_dataset_path(other) }.to have_enqueued_job(Evaluation::DatasetQualityJob).with(other.id)
    end

    it "answers 404 for an unknown id and enqueues nothing", :aggregate_failures do
      expect { post quality_evaluation_dataset_path(id: 0) }.not_to have_enqueued_job(Evaluation::DatasetQualityJob)
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "links to the dataset page" do
    it "links the dashboard to the dataset list" do
      get evaluation_root_path
      expect(response.body).to include(%(href="#{evaluation_datasets_path}"))
    end
  end
end
