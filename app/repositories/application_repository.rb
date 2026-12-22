module ApplicationRepository
  Error = ActiveRecord::ActiveRecordError

  def self.transaction(&) = ActiveRecord::Base.transaction(&)

  def self.rollback! = raise(ActiveRecord::Rollback)

  def self.save(record) = record.save

  def self.where_in(model, column, values) = model.where(column => values).to_a
end
