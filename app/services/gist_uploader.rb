require "net/http"
require "json"

class GistUploader
  GITHUB_API = "https://api.github.com".freeze
  API_VERSION = "2022-11-28".freeze
  GIST_ID_FORMAT = /\A[a-f0-9]{1,64}\z/i

  # Network failures and malformed HTTP responses, rescued at the +call+ boundary and returned as the Result's error.
  # Net::HTTPBadResponse and Net::HTTPHeaderSyntaxError are not Net::ProtocolErrors, so each is listed.
  NETWORK_ERRORS = [
    IOError, SystemCallError, SocketError, Timeout::Error, OpenSSL::SSL::SSLError,
    Net::ProtocolError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError
  ].freeze

  Result = Data.define(:url, :error) { include ServiceResult }

  class ApiError < StandardError; end
  class InvalidGistId < ApiError; end

  def self.call(content, token:, gist_id: nil, filename:) = new(token:, gist_id:, filename:).call(content)

  def initialize(token:, gist_id: nil, filename:)
    @token    = token
    @gist_id  = gist_id.presence
    @filename = filename
  end

  def self.from_env(filename:)
    new(token: ENV.fetch("GITHUB_TOKEN"), gist_id: ENV["GIST_ID"], filename: filename)
  end

  # Result with the gist's html_url, or with an ApiError (InvalidGistId, a GitHub error, a public gist) or a network
  # error and no url.
  def call(content)
    error = invalid_id_error || public_gist_error
    return failure(error) if error

    response = write(content)
    response.is_a?(ApiError) ? failure(response) : Result.new(url: response["html_url"]&.to_s, error: nil)
  rescue *NETWORK_ERRORS => error
    failure(error)
  end

  private

  def failure(error) = Result.new(url: nil, error:)

  def invalid_id_error
    id = @gist_id
    InvalidGistId.new("Invalid gist ID") unless id.nil? || GIST_ID_FORMAT.match?(id)
  end

  # Never overwrite a public gist: an ApiError when the gist is public or cannot be read, nil otherwise.
  def public_gist_error
    return unless @gist_id

    gist = request(:get, "/gists/#{@gist_id}")
    return gist if gist.is_a?(ApiError)

    ApiError.new("Refusing to update public gist") if gist["public"] == true
  end

  def write(content)
    body = { files: { @filename => { content: content } } }
    return request(:patch, "/gists/#{@gist_id}", body) if @gist_id

    request(:post, "/gists", body.merge(description: "Job interviews tracker", public: false))
  end

  # The response object, or an ApiError for a failed or unreadable response.
  def request(method, path, body = nil)
    uri = URI("#{GITHUB_API}#{path}")
    res = build_http_client(uri).request(build_http_request(method, uri, body))
    data = parse_body(res)
    return ApiError.new("GitHub API error (#{res.code})") if data.nil?
    return ApiError.new("Unexpected GitHub response payload") unless data.is_a?(Hash)
    return ApiError.new("#{res.code} #{data['message']}") unless res.is_a?(Net::HTTPSuccess)

    data
  end

  def parse_body(res)
    JSON.parse(res.body.to_s)
  rescue JSON::ParserError
    nil
  end

  def build_http_client(uri)
    http         = Net::HTTP.new(uri.hostname.to_s, uri.port)
    http.use_ssl = true
    http
  end

  def build_http_request(method, uri, body)
    klass                  = { get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch }.fetch(method)
    req                    = klass.new(uri)
    req["Authorization"]   = "Bearer #{@token}"
    req["Accept"]          = "application/vnd.github+json"
    req["X-GitHub-Api-Version"] = API_VERSION
    req["Content-Type"]    = "application/json"
    req.body               = JSON.generate(body) if body
    req
  end
end
