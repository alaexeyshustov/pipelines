# Carry the exception itself in +error+ so a job can re-raise it to reach its +retry_on+.
module ServiceResult
  def success? = error.nil?

  def failure? = !success?
end
