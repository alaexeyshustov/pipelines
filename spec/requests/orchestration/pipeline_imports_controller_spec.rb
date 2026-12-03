require "rails_helper"

RSpec.describe Orchestration::PipelineImportsController do
  describe "POST /orchestration/pipeline_imports" do
    let(:result_class) { Struct.new(:pipelines, :errors) }
    let(:file) do
      Rack::Test::UploadedFile.new(StringIO.new('{"format":"pipeline_export"}'), "application/json", original_filename: "p.json")
    end

    def stub_importer(pipelines: [], errors: [])
      result = result_class.new(pipelines, errors)
      stub_const("Orchestration::PipelineImporter", Class.new { define_singleton_method(:call) { |_hash| result } })
    end

    it "redirects with a notice listing the imported pipeline" do
      stub_importer(pipelines: [ build_stubbed(:orchestration_pipeline, name: "Imported One") ])

      post orchestration_pipeline_imports_path, params: { file: file }

      expect(response).to redirect_to(orchestration_pipelines_path)
      expect(flash[:notice]).to eq("Imported (disabled): Imported One.")
      expect(flash[:alert]).to be_nil
    end

    it "lists several imported pipelines as a sentence" do
      stub_importer(pipelines: [ build_stubbed(:orchestration_pipeline, name: "A"), build_stubbed(:orchestration_pipeline, name: "B") ])

      post orchestration_pipeline_imports_path, params: { file: file }

      expect(flash[:notice]).to eq("Imported (disabled): A and B.")
    end

    it "passes the parsed upload to the importer" do
      stub_importer
      allow(Orchestration::PipelineImporter).to receive(:call).and_call_original

      post orchestration_pipeline_imports_path, params: { file: file }

      expect(Orchestration::PipelineImporter).to have_received(:call).with("format" => "pipeline_export")
    end

    it "redirects with an alert joining the importer's errors" do
      stub_importer(errors: [ "Unknown agent keyword: x", "Missing step" ])

      post orchestration_pipeline_imports_path, params: { file: file }

      expect(response).to redirect_to(orchestration_pipelines_path)
      expect(flash[:alert]).to eq("Unknown agent keyword: x and Missing step")
      expect(flash[:notice]).to be_nil
    end

    it "redirects with an alert when the file param is a plain String instead of an upload" do
      post orchestration_pipeline_imports_path, params: { file: '{"format":"pipeline_export"}' }

      expect(response).to redirect_to(orchestration_pipelines_path)
      expect(flash[:alert]).to eq("File is not an uploaded file")
    end

    it "redirects with an alert when the upload is over the size limit" do
      stub_const("Orchestration::PipelineImportForm::MAX_BYTES", 10)

      post orchestration_pipeline_imports_path, params: { file: file }

      expect(response).to redirect_to(orchestration_pipelines_path)
      expect(flash[:alert]).to match(/too large/i)
    end

    it "redirects with an alert when the upload is not a JSON object" do
      bad = Rack::Test::UploadedFile.new(StringIO.new("[1]"), "application/json", original_filename: "p.json")

      post orchestration_pipeline_imports_path, params: { file: bad }

      expect(flash[:alert]).to eq("File is not valid JSON")
    end

    it "redirects with an alert when no file is given" do
      post orchestration_pipeline_imports_path

      expect(response).to redirect_to(orchestration_pipelines_path)
      expect(flash[:alert]).to eq("File can't be blank")
    end

    it "imports a real exported pipeline end to end, disabled" do
      pipeline = create(:orchestration_pipeline, name: "Roundtrip")
      export = Orchestration::PipelineExporter.call([ pipeline ])
      pipeline.destroy!
      upload = Rack::Test::UploadedFile.new(StringIO.new(export.to_json), "application/json", original_filename: "p.json")

      post orchestration_pipeline_imports_path, params: { file: upload }

      expect(flash[:notice]).to eq("Imported (disabled): Roundtrip.")
      expect(Orchestration::Pipeline.find_by!(name: "Roundtrip")).not_to be_enabled
    end
  end
end
