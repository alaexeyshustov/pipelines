# The shared shape of a service's Result (GH #230, .agents/rules/services.md). Services never raise: they rescue the
# errors they expect at their +call+ boundary, or build one for an expected failure, and return it in the Result's
# +error+ member, which is nil on success. Include this module in a Data.define Result that has an +error+ member:
#
#   Result = Data.define(:url, :error) { include ServiceResult }
#
#   result = GistUploader.call(csv, token:, filename:)
#   result.failure? ? flash[:alert] = result.error.message : redirect_to(result.url)
#
# The error is the exception itself, so a job can re-raise it to reach its +retry_on+.
module ServiceResult
  def success? = error.nil?

  def failure? = !success?
end
