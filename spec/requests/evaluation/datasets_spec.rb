require "rails_helper"

RSpec.describe "Evaluation::Datasets" do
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
end
