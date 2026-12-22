class Interview < ApplicationRecord
  include Searchable
  include Batchable
  # No dependent: callback; emails.interview_id is nulled by the foreign key (on_delete: :nullify) in the database.
  has_many :emails, dependent: nil

  validates :company, :job_title, presence: true
  validates :job_title, uniqueness: { scope: :company }

  STATUSES = %w[pending_reply having_interviews rejected offer_received].freeze
  COLUMN_NAMES = %w[
    id company job_title status applied_at rejected_at
    first_interview_at second_interview_at third_interview_at fourth_interview_at
  ].freeze

  GENDER_MARKER = %r{
    \s*[(\[]\s*(?:(?:[mwfdxi]\s*/\s*){1,2}[mwfdxi][*+]?|all\s+genders?|alle\s+geschlechter|gn)\s*[)\]]
    | (?<![\w/])(?:[mwfdxi]/){1,2}[mwfdxi](?![\w/])
  }xi
  TRAILING_SEPARATORS = /[\s\-\u2013\u2014,:|]+\z/

  # Strip LLM-varied gender markers ("(m/w/d)") so one application doesn't split into multiple Interviews,
  # while keeping other parenthesised text ("Engineer (Backend)") that distinguishes real postings.
  def self.normalize_name(value)
    squished = value.to_s.squish
    name = squished.gsub(GENDER_MARKER, " ").sub(TRAILING_SEPARATORS, "").squish
    name.empty? ? squished : name
  end

  def self.tool_column_names = COLUMN_NAMES

  def self.tool_writable_column_names = COLUMN_NAMES - [ "id" ]

  def self.as_rows(scope = all)
    scope.order(:company, :job_title).map do |r|
      COLUMN_NAMES.index_with { |col| r.public_send(col)&.to_s }
    end
  end
end
