module Orchestration
  class PipelineRun < ApplicationRecord
    self.table_name = "orchestration_pipeline_runs"

    STATUSES = %w[pending running completed failed].freeze
    ACTIVE_STATUSES = %w[pending running].freeze
    TERMINAL_STATUSES = %w[completed failed].freeze
    TRIGGERED_BY = %w[manual schedule].freeze
    STALE_AFTER = 10.minutes
    # Much longer than STALE_AFTER so a stale run waiting to be taken over is not swept as abandoned.
    ABANDONED_AFTER = 1.hour
    ABANDONED_ERROR = "Abandoned: no sign of life for over #{ABANDONED_AFTER.inspect}".freeze
    # Shared by stale, blocking, and unblocked_sql so their liveness checks never disagree.
    LAST_SIGN_OF_LIFE_SQL = "COALESCE(heartbeat_at, started_at, created_at)".freeze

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

    def self.unblocked_sql
      <<~SQL.squish
        NOT EXISTS (SELECT 1 FROM #{table_name} other
                    WHERE other.pipeline_id = #{table_name}.pipeline_id AND other.id <> #{table_name}.id
                      AND other.status IN ('pending', 'running') AND #{LAST_SIGN_OF_LIFE_SQL} >= ?)
      SQL
    end

    def self.claim(id)
      token = SecureRandom.uuid
      now = Time.current
      claimed = claimable.where(id: id).where(unblocked_sql, STALE_AFTER.ago).update_all([
        "status = 'running', claim_token = ?, heartbeat_at = ?, started_at = COALESCE(started_at, ?), " \
        "error = NULL, finished_at = NULL, updated_at = ?", token, now, now, now
      ])
      token if claimed == 1
    end

    def self.fail_abandoned(error: ABANDONED_ERROR, older_than: ABANDONED_AFTER, now: Time.current)
      ids = abandoned(older_than).ids
      where(id: ids).update_all([
        "status = 'failed', claim_token = NULL, error = ?, finished_at = #{LAST_SIGN_OF_LIFE_SQL}, updated_at = ?", error, now
      ])
      ActionRun.fail_active(ids, error, now)
      ids.size
    end

    def owned_update(token, attributes)
      now = Time.current
      updated = self.class.where(id: id, claim_token: token).update_all(attributes.merge(updated_at: now))
      return false if updated.zero?

      assign_attributes(attributes)
      clear_attribute_changes(attributes.keys.map(&:to_s))
      true
    end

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
