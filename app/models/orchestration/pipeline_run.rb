module Orchestration
  class PipelineRun < ApplicationRecord
    self.table_name = "orchestration_pipeline_runs"

    STATUSES = %w[pending running completed failed].freeze
    ACTIVE_STATUSES = %w[pending running].freeze
    TERMINAL_STATUSES = %w[completed failed].freeze
    TRIGGERED_BY = %w[manual schedule].freeze
    # An in-progress run that has not shown a sign of life (heartbeat_at, else started_at, else created_at) for this
    # long is taken for dead (its job was lost, e.g. on a deploy) and stops blocking new runs.
    STALE_AFTER = 10.minutes
    # An in-progress run idle for this long is abandoned for good: the sweep (+fail_abandoned+) fails it. Much longer
    # than STALE_AFTER, so a run that is merely waiting to be taken over is not swept.
    ABANDONED_AFTER = 1.hour
    ABANDONED_ERROR = "Abandoned: no sign of life for over #{ABANDONED_AFTER.inspect}".freeze
    # The moment of the latest sign of life; shared by +stale+, +blocking+ and +unblocked_sql+ so they never disagree.
    LAST_SIGN_OF_LIFE_SQL = "COALESCE(heartbeat_at, started_at, created_at)".freeze

    # The sources of a run (bound: the id of its direct source), the oldest first.
    SOURCE_CHAIN_SQL = <<~SQL.squish.freeze
      WITH RECURSIVE chain(id, source_id, depth) AS (
        SELECT id, source_pipeline_run_id, 0 FROM orchestration_pipeline_runs WHERE id = ?
        UNION ALL
        SELECT runs.id, runs.source_pipeline_run_id, chain.depth + 1
        FROM orchestration_pipeline_runs runs JOIN chain ON runs.id = chain.source_id
      )
      SELECT runs.* FROM orchestration_pipeline_runs runs JOIN chain ON chain.id = runs.id ORDER BY chain.depth DESC
    SQL

    belongs_to :pipeline, class_name: "Orchestration::Pipeline"
    has_many :action_runs, class_name: "Orchestration::ActionRun", dependent: :destroy
    # A run that targets one step; its target step and the run whose outputs it continues from (nil: a chain root).
    belongs_to :target_step, class_name: "Orchestration::Step", optional: true, inverse_of: false
    belongs_to :source_run, class_name: "Orchestration::PipelineRun", foreign_key: :source_pipeline_run_id, optional: true,
                            inverse_of: false

    validates :status, presence: true, inclusion: { in: STATUSES }
    validates :triggered_by, inclusion: { in: TRIGGERED_BY }, allow_nil: true

    scope :full, -> { where(target_step_id: nil) }
    scope :single_step, -> { where.not(target_step_id: nil) }
    scope :recent_first, -> { order(created_at: :desc) }
    scope :in_progress, -> { where(status: ACTIVE_STATUSES) }
    scope :blocking, -> { in_progress.where("#{LAST_SIGN_OF_LIFE_SQL} >= ?", STALE_AFTER.ago) }
    scope :stale, -> { in_progress.where("#{LAST_SIGN_OF_LIFE_SQL} < ?", STALE_AFTER.ago) }
    scope :abandoned, ->(older_than = ABANDONED_AFTER) { in_progress.where("#{LAST_SIGN_OF_LIFE_SQL} < ?", older_than.ago) }
    scope :resumable, -> { where(status: "failed").or(stale) }
    scope :claimable, -> { where(status: "pending").or(where(status: "running").merge(stale)) }

    # Matches when no other run of the same pipeline blocks this one (the row is the one being updated).
    def self.unblocked_sql
      <<~SQL.squish
        NOT EXISTS (SELECT 1 FROM #{table_name} other
                    WHERE other.pipeline_id = #{table_name}.pipeline_id AND other.id <> #{table_name}.id
                      AND other.status IN ('pending', 'running') AND #{LAST_SIGN_OF_LIFE_SQL} >= ?)
      SQL
    end

    # Takes the run for one worker in a single conditional UPDATE and returns its token, or nil when the run is
    # not claimable (finished, held by a live worker, or another run of the pipeline is in progress).
    def self.claim(id)
      token = SecureRandom.uuid
      now = Time.current
      claimed = claimable.where(id: id).where(unblocked_sql, STALE_AFTER.ago).update_all([
        "status = 'running', claim_token = ?, heartbeat_at = ?, started_at = COALESCE(started_at, ?), " \
        "error = NULL, finished_at = NULL, updated_at = ?", token, now, now, now
      ])
      token if claimed == 1
    end

    # Fails the abandoned runs and their active action runs, and returns how many runs it failed. A swept run finishes
    # at its last sign of life, its action runs now. The caller wraps it in a transaction (PipelineRunRepository).
    def self.fail_abandoned(error: ABANDONED_ERROR, older_than: ABANDONED_AFTER, now: Time.current)
      ids = abandoned(older_than).ids
      where(id: ids).update_all([
        "status = 'failed', claim_token = NULL, error = ?, finished_at = #{LAST_SIGN_OF_LIFE_SQL}, updated_at = ?", error, now
      ])
      ActionRun.active.where(pipeline_run_id: ids).update_all(status: "failed", error:, finished_at: now, updated_at: now)
      ids.size
    end

    # Writes +attributes+ only while +token+ still owns the run; false once another worker has taken it over.
    def owned_update(token, attributes)
      now = Time.current
      updated = self.class.where(id: id, claim_token: token).update_all(attributes.merge(updated_at: now))
      return false if updated.zero?

      assign_attributes(attributes)
      clear_attribute_changes(attributes.keys.map(&:to_s))
      true
    end

    # The sources this run continues from, oldest first, ending with the run itself, read in one query.
    def source_chain
      return [ self ] unless source_pipeline_run_id

      self.class.find_by_sql([ SOURCE_CHAIN_SQL, source_pipeline_run_id ]) + [ self ]
    end

    def single_step?
      !target_step_id.nil?
    end

    def scope_label
      target_step&.name || "Full"
    end

    # Finished or failed work that can be cleared: not in progress, and not a completed full run (the pipeline's record).
    def deletable?
      return false if ACTIVE_STATUSES.include?(status)

      status != "completed" || single_step?
    end

    def stale?
      return false unless ACTIVE_STATUSES.include?(status)

      last = heartbeat_at || started_at || created_at
      !last.nil? && last < STALE_AFTER.ago # steep:ignore
    end

    def resumable?
      status == "failed" || stale?
    end

    # Puts a failed or stale run back to pending so a PipelineRunJob can pick it up; the caller enqueues the job.
    def resume
      return true if reset_for_resume

      errors.add(:base, resume_refusal)
      false
    end

    private

    def reset_for_resume
      now = Time.current
      self.class.resumable.where(id: id).where(self.class.unblocked_sql, STALE_AFTER.ago).update_all(
        status: "pending", error: nil, finished_at: nil, heartbeat_at: now, claim_token: nil, updated_at: now
      ) == 1
    end

    def resume_refusal
      current = self.class.where(id: id).pick(:status)
      if current == "completed"
        "A completed run cannot be resumed."
      elsif self.class.where(pipeline_id: pipeline_id).where.not(id: id).blocking.exists?
        "Another run of this pipeline is in progress."
      else
        "The run is still active."
      end
    end
  end
end
