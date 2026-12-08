require 'rails_helper'

RSpec.describe Records::InsertRowsTool do
  subject(:tool) { described_class.new }

  describe 'interviews' do
    let(:row) { { 'company' => 'Globex', 'job_title' => 'Developer', 'status' => 'pending_reply' } }

    it 'inserts a valid row and returns the count' do
      result = tool.execute(table: 'interviews', data: [ row ].to_json)
      expect(result[:rows_added]).to eq(1)
      expect(Interview.count).to eq(1)
    end

    it 'skips duplicate company+job_title pairs and returns the existing id' do
      existing = create(:interview, company: 'Globex', job_title: 'Developer')
      result = tool.execute(table: 'interviews', data: [ row ].to_json)
      expect(result[:rows_added]).to eq(0)
      expect(result[:duplicate]).to eq([ { existing_id: existing.id } ])
    end

    it 'ignores a caller-supplied id and lets the database assign one' do
      result = tool.execute(table: 'interviews', data: [ row.merge('id' => 987_654) ].to_json)

      expect(result[:rows_added]).to eq(1)
      expect(result[:ids]).not_to include(987_654)
      expect(Interview.exists?(987_654)).to be false
    end

    it 'skips a row that has only an id' do
      result = tool.execute(table: 'interviews', data: [ { 'id' => 5 } ].to_json)
      expect(result[:rows_added]).to eq(0)
    end

    it 'skips rows missing required columns' do
      result = tool.execute(table: 'interviews', data: [ { 'company' => 'Acme' } ].to_json)
      expect(result[:rows_added]).to eq(0)
    end

    it 'inserts when only the scope column differs (same job_title, different company)' do
      create(:interview, company: 'Globex', job_title: 'Developer')
      other_company_row = { 'company' => 'OtherCorp', 'job_title' => 'Developer', 'status' => 'pending_reply' }

      result = tool.execute(table: 'interviews', data: [ other_company_row ].to_json)

      expect(result[:rows_added]).to eq(1)
      expect(result[:duplicate]).to eq([])
    end

    it 'does not find a duplicate when the scope column is absent; reports as invalid instead' do
      create(:interview, company: 'Globex', job_title: 'Developer')
      scopeless_row = { 'job_title' => 'Developer', 'status' => 'pending_reply' }

      result = tool.execute(table: 'interviews', data: [ scopeless_row ].to_json)

      expect(result[:rows_added]).to eq(0)
      expect(result[:duplicate]).to eq([])
      expect(result[:invalids]).not_to be_empty
    end
  end

  it 'raises ArgumentError when data is not a JSON array' do
    expect { tool.execute(table: 'interviews', data: '{}') }.to raise_error(ArgumentError, /must be a JSON array/)
  end

  it 'returns invalid_data status when data is not valid JSON' do
    result = tool.execute(table: 'interviews', data: 'not-json')
    expect(result[:status]).to eq('invalid_data')
    expect(result[:error]).to be_present
  end

  it 'returns an error for an unknown table' do
    result = tool.execute(table: 'unknown', data: '[]')
    expect(result[:status]).to eq('insert_failed')
    expect(result[:error]).to include('Unknown table')
  end

  describe '#extract_scope_columns' do
    def scope_columns(scope_opt) = tool.send(:extract_scope_columns, scope_opt)

    it 'returns an empty list when there is no scope' do
      expect(scope_columns(nil)).to eq([])
    end

    it 'wraps a single symbol scope as a string' do
      expect(scope_columns(:company)).to eq([ 'company' ])
    end

    it 'wraps a single string scope' do
      expect(scope_columns('company')).to eq([ 'company' ])
    end

    it 'converts every symbol and string of an array scope to strings, in order' do
      expect(scope_columns([ :company, 'job_title', :status ])).to eq(%w[company job_title status])
    end

    it 'drops array entries that are neither strings nor symbols' do
      expect(scope_columns([ :company, 1, nil, [ :nested ], 'job_title' ])).to eq(%w[company job_title])
    end

    it 'accepts String subclasses in an array scope' do
      column = stub_const('ColumnName', Class.new(String)).new('company')

      expect(scope_columns([ column ])).to eq([ 'company' ])
    end

    it 'returns an empty list for an empty array' do
      expect(scope_columns([])).to eq([])
    end

    it 'ignores scopes of other types' do
      expect(scope_columns(1)).to eq([])
      expect(scope_columns({ company: 1 })).to eq([])
    end
  end
end
