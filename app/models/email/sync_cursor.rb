class Email::SyncCursor < ApplicationRecord
  self.table_name = "email_sync_cursors"

  DEFAULT_MAILBOX = "INBOX".freeze
  # After MAX_FAILED_RUNS consecutive failed runs, sync moves on so one poison message cannot stall the cursor forever.
  MAX_FAILED_RUNS = 3

  validates :provider, inclusion: { in: Email::PROVIDERS }
  validates :account, :mailbox, presence: true
  validates :account, uniqueness: { scope: %i[provider mailbox] }

  def self.for(provider:, account:, mailbox: DEFAULT_MAILBOX)
    find_or_initialize_by(provider: provider, account: account, mailbox: mailbox)
  end

  def advance!(history_id: nil, uid_validity: nil, last_uid: nil)
    with_current_row do
      self.history_id = history_id if history_id && newer_history_id?(history_id)
      self.uid_validity = uid_validity if uid_validity
      self.last_uid = last_uid if last_uid && newer_uid?(last_uid)
      self.last_synced_at = Time.current
      self.failed_runs = 0
      save!
    end
  end

  def reset!(history_id: nil, uid_validity: nil, last_uid: nil)
    with_current_row do
      now = Time.current
      self.last_synced_at = now
      self.last_rescan_at = now
      self.failed_runs = 0
      assign_attributes(history_id:, uid_validity:, last_uid:) unless rewinds?(history_id, uid_validity, last_uid)
      save!
    end
  end

  def usable?
    last_synced_at.present? && (history_id.present? || (!uid_validity.nil? && !last_uid.nil?))
  end

  private

  # Reload under a write lock so a stale or overlapping run cannot rewind the cursor.
  def with_current_row(&)
    transaction do
      reload(lock: true) if persisted?
      yield
    end
  end

  def rewinds?(candidate_history_id, candidate_uid_validity, candidate_last_uid)
    older_history?(candidate_history_id) || older_uid?(candidate_uid_validity, candidate_last_uid)
  end

  def older_history?(candidate)
    !candidate.nil? && !history_id.nil? && candidate.to_i < history_id.to_i
  end

  def older_uid?(candidate_uid_validity, candidate)
    current = last_uid
    return false if candidate.nil? || current.nil?

    candidate_uid_validity == uid_validity && candidate < current
  end

  def newer_history_id?(candidate)
    current = self.history_id
    current.nil? || candidate.to_i > current.to_i
  end

  def newer_uid?(candidate)
    current = last_uid
    current.nil? || candidate > current || (uid_validity_changed? && !uid_validity_was.nil?)
  end
end
