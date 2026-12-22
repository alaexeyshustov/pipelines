module Orchestration
  # Tokens and cost of the LLM calls made by pipeline runs (ruby_llm_usages rows of the run's workflow, see
  # UsageWorkflow). One grouped query per map, any number of runs.
  #
  #   Orchestration::PipelineRunUsageQuery.call(run_ids: [1, 2]).by_run[1].cost  # => BigDecimal
  #
  # +by_run+ is keyed by run id, +by_step+ by [run id, UsageWorkflow.step_id(step)] (a step id repeats in every run
  # of a pipeline). Rows without a step count toward the run only. Only succeeded attempts are summed; attempts
  # whose model has no pricing contribute tokens but no cost. Runs and steps without usage map to EMPTY.
  class PipelineRunUsageQuery
    PLACEHOLDER = "—".freeze

    class Usage < Data.define(:input_tokens, :output_tokens, :total_tokens, :cost, :calls)
      # "—" when nothing was called, otherwise dollars to four decimals ("$0.0000" for an unpriced model).
      def cost_label
        calls.zero? ? PLACEHOLDER : format("$%.4f", cost)
      end

      # "2,000 in / 500 out"
      def tokens_label
        return PLACEHOLDER if calls.zero?

        helper = ActiveSupport::NumberHelper
        "#{helper.number_to_delimited(input_tokens)} in / #{helper.number_to_delimited(output_tokens)} out"
      end
    end

    Result = Data.define(:by_run, :by_step)

    EMPTY = Usage.new(input_tokens: 0, output_tokens: 0, total_tokens: 0, cost: BigDecimal("0"), calls: 0).freeze

    TOTALS = [ Arel.sql("COUNT(*)"), Arel.sql("COALESCE(SUM(input_tokens), 0)"), Arel.sql("COALESCE(SUM(output_tokens), 0)"),
               Arel.sql("COALESCE(SUM(total_cost), 0)") ].freeze

    def self.call(run_ids:)
      new(run_ids:).call
    end

    def initialize(run_ids:)
      @run_ids = Array(run_ids)
      @run_id_by_workflow = @run_ids.index_by { |id| UsageWorkflow.run_id_for(id) }
    end

    def call
      return Result.new(by_run: Hash.new(EMPTY), by_step: Hash.new(EMPTY)) if @run_ids.empty?

      Result.new(by_run: Hash.new(EMPTY).merge(totals_by_run), by_step: Hash.new(EMPTY).merge(totals_by_step))
    end

    private

    # RubyLLM's usage model is not in our RBS, so its query stays untyped.
    def scope
      usage = RubyLLM::ActiveRecord::Usage
      usage.where(workflow_id: @run_id_by_workflow.keys, status: "succeeded") # steep:ignore
    end

    def totals_by_run
      scope.group(:workflow_id).pluck(:workflow_id, *TOTALS).to_h do |workflow_id, *row|
        [ @run_id_by_workflow.fetch(workflow_id), build_usage(row) ]
      end
    end

    def totals_by_step
      scope.where.not(workflow_step_id: nil).group(:workflow_id, :workflow_step_id).pluck(:workflow_id, :workflow_step_id, *TOTALS)
           .to_h do |workflow_id, step_id, *row|
        [ [ @run_id_by_workflow.fetch(workflow_id), step_id ], build_usage(row) ]
      end
    end

    def build_usage(row)
      calls, input, output, cost = row.map(&:to_s)
      Usage.new(input_tokens: input.to_i, output_tokens: output.to_i, total_tokens: input.to_i + output.to_i,
                cost: BigDecimal(cost.to_s), calls: calls.to_i)
    end
  end
end
