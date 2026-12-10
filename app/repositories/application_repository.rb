# The persistence layer (app/repositories; the +persistence+ layer in Archspec.rb, GH #230). Orchestration
# (lib/orchestration) reads and writes records only through it: a repository hides ActiveRecord queries, writes and
# transactions, takes and returns records and ids, and records are passed around as values.
#
# Transactions: a repository method opens one when it writes several rows itself. A caller that needs several
# repository calls in one transaction wraps them in +transaction+: an exception raised inside rolls it back and
# propagates, +rollback!+ rolls it back quietly.
module ApplicationRepository
  # Raised by a write the database refuses (an invalid record, a constraint).
  Error = ActiveRecord::ActiveRecordError

  # Runs the block in one transaction and returns its value (nil after +rollback!+).
  def self.transaction(&) = ActiveRecord::Base.transaction(&)

  # Rolls back the enclosing +transaction+ without an error.
  def self.rollback! = raise(ActiveRecord::Rollback)

  # Saves +record+; false, with its errors set, when it is invalid.
  def self.save(record) = record.save

  # The rows of +model+ whose +column+ holds one of +values+.
  def self.where_in(model, column, values) = model.where(column => values).to_a
end
