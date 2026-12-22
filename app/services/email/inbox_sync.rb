class Email::InboxSync
  Result = Data.define(:mode, :counts, :email_ids, :error) { include ServiceResult }

  class GmailInbox
    # Read profile before listing so mail arriving during the sync is picked up next run.
    def initialize
      @profile = Emails.profile(Emails::GMAIL)
    end

    def cursor
      Email::SyncCursor.for(provider: Emails::GMAIL, account: @profile.fetch(:email_address))
    end

    def incremental_ids(cursor)
      Emails.inbox_message_ids_since(Emails::GMAIL, cursor.history_id.to_s)
    rescue Emails::HistoryExpiredError
      nil
    end

    def window_ids(from, before)
      Emails.inbox_message_ids_after(Emails::GMAIL, from, before:)
    end

    def position(_mode)
      { history_id: @profile.fetch(:history_id) }
    end
  end

  class YahooInbox
    def initialize
      @status = nil
      @uids = Array.new
    end

    def cursor
      Email::SyncCursor.for(provider: Emails::YAHOO, account: Emails.account(Emails::YAHOO))
    end

    # Changed UIDVALIDITY invalidates all previous UIDs; returning nil triggers a rescan window.
    def incremental_ids(cursor)
      return if cursor.uid_validity != read_status.uid_validity

      ids_for(Emails.inbox_uids_after(Emails::YAHOO, cursor.last_uid.to_i))
    end

    def window_ids(from, before)
      read_status
      ids_for(Emails.inbox_uids_since(Emails::YAHOO, from, before:))
    end

    # Window/rescan uses mailbox highest UID so an empty window still leaves a UID to continue from.
    def position(mode)
      { uid_validity:, last_uid: mode == "incremental" ? @uids.max : read_status.last_uid }
    end

    private

    def ids_for(uids)
      @uids = uids
      uids.map { |uid| "#{uid_validity}:#{uid}" }
    end

    def uid_validity
      read_status.uid_validity
    end

    # Read once before listing so mail arriving during the sync is picked up next run.
    def read_status
      @status ||= Emails.inbox_status(Emails::YAHOO)
    end
  end

  INBOXES = { Emails::GMAIL => GmailInbox, Emails::YAHOO => YahooInbox }.freeze

  def self.call(provider:, date_from:, date_to:)
    new(provider:, date_from:, date_to:).call
  end

  def initialize(provider:, date_from:, date_to:)
    @provider = provider
    @date_from = date_from
    @date_to = date_to
    @mode = nil
  end

  def call
    inbox_class = INBOXES[@provider]
    return failure(ArgumentError.new("Unsupported email provider: #{@provider}")) unless inbox_class

    inbox = inbox_class.new
    run(inbox, inbox.cursor)
  rescue StandardError => error
    failure(error)
  end

  private

  def failure(error) = Result.new(mode: @mode, counts: nil, email_ids: nil, error:)

  def run(inbox, cursor)
    mode, ids = list(inbox, cursor)

    result, failed_ids = store_all(mode, ids)
    return result if mode == "historical" || hold_cursor?(cursor, failed_ids)

    position = inbox.position(mode) #: Email::SyncCursor::position
    # steep cannot type a double splat of a record
    mode == "incremental" ? cursor.advance!(**position) : cursor.reset!(**position)
    result
  end

  def today
    Date.current
  end

  def open_end?
    date_to = @date_to
    date_to.nil? || date_to >= today
  end

  def window_start(cursor)
    cursor.last_synced_at.in_time_zone.to_date - 1 if cursor.usable? # steep:ignore
  end

  def list(inbox, cursor)
    w = window_start(cursor)
    from = @date_from || w || (today - Email.backfill_days)
    return window(inbox, "historical", from, (@date_to.to_date + 1).beginning_of_day) unless open_end? # steep:ignore
    return window(inbox, "window", from) unless w && incremental?(w)

    incremental(inbox, cursor, w)
  end

  def incremental?(window_start)
    date_from = @date_from
    date_from.nil? || date_from >= window_start
  end

  def incremental(inbox, cursor, window_start)
    @mode = "incremental"
    ids = inbox.incremental_ids(cursor)
    ids ? [ "incremental", ids ] : window(inbox, "rescan_window", window_start)
  end

  def window(inbox, mode, from, before = nil)
    @mode = mode
    [ mode, inbox.window_ids(from.beginning_of_day, before) ]
  end

  def hold_cursor?(cursor, failed_ids)
    return false if failed_ids.empty?

    cursor.failed_runs += 1
    if cursor.failed_runs >= Email::SyncCursor::MAX_FAILED_RUNS
      Rails.logger.warn("#{@provider} sync moves the cursor past #{cursor.failed_runs} failed runs; failed messages: #{failed_ids.join(', ')}")
      return false
    end

    cursor.save!
    true
  end

  def store_all(mode, ids)
    known = Email.where(provider: @provider, provider_message_id: ids).pluck(:provider_message_id).to_set
    outcomes = ids.map do |message_id|
      Orchestration::Heartbeat.beat
      outcome, email = store(message_id, known)
      [ message_id, outcome, email ] # : [String, String, Email?]
    end
    failed_ids = outcomes.select { |(_id, outcome, _email)| outcome == "failed" }.map(&:first)
    email_ids = outcomes.filter_map { |(_id, _outcome, email)| email&.id }
    [ Result.new(mode:, counts: counts_for(mode, ids.size, outcomes), email_ids:, error: nil), failed_ids ]
  end

  def counts_for(mode, fetched, outcomes)
    { "mode" => mode, "fetched" => fetched, "stored" => 0, "duplicates" => 0, "failed" => 0 }
      .merge(outcomes.map { |(_id, outcome, _email)| outcome }.tally)
  end

  def store(message_id, known)
    return [ "duplicates", nil ] if known.include?(message_id)

    [ "stored", Email.create!(attributes_for(Emails.fetch_message(@provider, message_id))) ]
  rescue ActiveRecord::RecordNotUnique
    [ "duplicates", nil ]
  rescue StandardError => error
    Rails.logger.error("Email #{@provider}/#{message_id} failed: #{error.class}: #{error.message}")
    [ "failed", nil ]
  end

  def attributes_for(message)
    {
      provider: @provider, provider_message_id: message.fetch(:id), from_address: message.fetch(:from),
      to_address: message.fetch(:to), subject: message.fetch(:subject), date: message.fetch(:date),
      body: message.fetch(:body), html_body: message.fetch(:html_body), source_url: message.fetch(:source_url)
    }
  end
end
