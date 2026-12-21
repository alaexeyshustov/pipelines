require 'rails_helper'

RSpec.describe Orchestration::ActionRun do
  it { expect(described_class.table_name).to eq("orchestration_action_runs") }

  describe 'validations' do
    it 'is valid with required attributes' do
      action_run = build(:orchestration_action_run)
      expect(action_run).to be_valid
    end

    it_behaves_like 'requires attribute', :status, :orchestration_action_run
    it_behaves_like 'rejects invalid attribute value', :status, :orchestration_action_run, 'bogus'
    it_behaves_like 'accepts valid statuses', :orchestration_action_run, %w[pending running completed failed]

    it 'contains expected STATUSES' do
      expect(Orchestration::ActionRun::STATUSES).to eq(%w[pending running completed failed])
    end

    it 'contains expected ACTIVE_STATUSES' do
      expect(Orchestration::ActionRun::ACTIVE_STATUSES).to eq(%w[pending running])
    end
  end

  describe '.active' do
    it 'returns pending and running action runs and excludes completed and failed ones' do
      pending, running, completed, failed = %w[pending running completed failed].map do |status|
        create(:orchestration_action_run, status:)
      end

      expect(described_class.active).to contain_exactly(pending, running)
      expect(described_class.active).not_to include(completed, failed)
    end
  end

  describe '.fail_active' do
    it 'fails only the active action runs of the given pipeline runs and returns how many' do
      run, other = create_list(:orchestration_pipeline_run, 2)
      now = Time.zone.parse('2026-01-01 12:00')
      running = create(:orchestration_action_run, pipeline_run: run, status: 'running')
      completed = create(:orchestration_action_run, pipeline_run: run, status: 'completed')
      untouched = create(:orchestration_action_run, pipeline_run: other, status: 'running')

      expect(described_class.fail_active([ run.id ], 'boom', now)).to eq(1)

      rows = described_class.where(id: [ running.id, completed.id, untouched.id ]).order(:id)
                            .pluck(:status, :error, :finished_at, :updated_at)
      expect(rows).to eq([ [ 'failed', 'boom', now, now ], [ 'completed', nil, completed.finished_at, completed.updated_at ],
                           [ 'running', nil, nil, untouched.updated_at ] ])
    end
  end

  describe 'associations' do
    it 'optionally belongs to a chat' do
      action_run = create(:orchestration_action_run)
      expect(action_run.chat).to be_nil
    end
  end

  describe 'uniqueness per (pipeline_run, step_action) (GH #185)' do
    let(:pipeline_run) { create(:orchestration_pipeline_run) }
    let(:step_action) { create(:orchestration_step_action) }

    it 'rejects a second row for the same pipeline run and step action at the database level' do
      create(:orchestration_action_run, pipeline_run: pipeline_run, step_action: step_action)

      expect { create(:orchestration_action_run, pipeline_run: pipeline_run, step_action: step_action) }
        .to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'allows the same step action in another pipeline run' do
      create(:orchestration_action_run, pipeline_run: pipeline_run, step_action: step_action)

      expect { create(:orchestration_action_run, step_action: step_action) }.not_to raise_error
    end

    it 'allows another step action in the same pipeline run' do
      create(:orchestration_action_run, pipeline_run: pipeline_run, step_action: step_action)

      expect { create(:orchestration_action_run, pipeline_run: pipeline_run) }.not_to raise_error
    end
  end

  describe '#ground_truth' do
    it 'returns the full output value' do
      action_run = create(:orchestration_action_run, output: { 'classification' => 'offer' })
      expect(action_run.ground_truth).to eq({ 'classification' => 'offer' })
    end

    it 'returns nil when output is blank' do
      action_run = create(:orchestration_action_run, output: nil)
      expect(action_run.ground_truth).to be_nil
    end
  end

  describe '#index_attributes' do
    it 'returns hash with status and action name' do
      action_run = create(:orchestration_action_run, status: 'completed')
      result = action_run.index_attributes
      expect(result).to include(status: 'completed')
      expect(result).to have_key(:action)
    end
  end

  describe '#show_attributes' do
    it 'returns hash including input, output, status, and error_details' do
      action_run = create(:orchestration_action_run,
                          status: 'completed',
                          input: { 'email' => 'test' },
                          output: { 'result' => 'ok' },
                          error_details: { 'category' => 'provider_http_error' })
      expect(action_run.show_attributes).to include(
        status: 'completed', input: { 'email' => 'test' }, output: { 'result' => 'ok' },
        error_details: { 'category' => 'provider_http_error' }
      )
    end
  end

  describe '#to_llm_context' do
    it 'returns hash with input, action, status, and agent_snapshot' do
      action_run = create(:orchestration_action_run, input: { 'email' => 'test body' }, agent_snapshot: { 'model' => 'mistral' })
      expect(action_run.to_llm_context).to include(
        input: anything, action: anything, status: anything, agent_snapshot: { 'model' => 'mistral' }
      )
    end
  end
end
