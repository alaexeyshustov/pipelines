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
    # The moment of the latest sign of life; shared by +stale+, +blocking+ and +unblocked_sql+ so they never disagree.
    LAST_SIGN_OF_LIFE_SQL = "COALESCE(heartbeat_at, started_at, created_at)".freeze

    belongs_to :pipeline, class_name: "Orchestration::Pipeline"
    has_many :action_runs, class_name: "Orchestration::ActionRun", dependent: :destroy

    validates :status, presence: true, inclusion: { in: STATUSES }
    validates :triggered_by, inclusion: { in: TRIGGERED_BY }, allow_nil: true

    scope :recent_first, -> { order(created_at: :desc) }
    scope :in_progress, -> { where(status: ACTIVE_STATUSES) }
    scope :blocking, -> { in_progress.where("#{LAST_SIGN_OF_LIFE_SQL} >= ?", STALE_AFTER.ago) }
    scope :stale, -> { in_progress.where("#{LAST_SIGN_OF_LIFE_SQL} < ?", STALE_AFTER.ago) }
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

    # Writes +attributes+ only while +token+ still owns the run; false once another worker has taken it over.
    def owned_update(token, attributes)
      now = Time.current
      updated = self.class.where(id: id, claim_token: token).update_all(attributes.merge(updated_at: now))
      return false if updated.zero?

      assign_attributes(attributes)
      clear_attribute_changes(attributes.keys.map(&:to_s))
      true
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
