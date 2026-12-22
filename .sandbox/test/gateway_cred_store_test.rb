require "minitest/autorun"
require "base64"
require "fileutils"
require "open3"
require "shellwords"
require "tmpdir"

begin
  require_relative "../bin/sandbox_network"
rescue LoadError => error
  HELPER_LOAD_ERROR = error
end

# .sandbox/gateway/cred-store.sh, installed in the gateway as /usr/local/bin/gateway-cred-store (GH #268):
#
#   gateway-cred-store NAME...        stdin: "NAME BASE64" lines, then "END <count>"
#
# `sandbox-network load-credentials` pipes the batch through `podman exec -i`. The script keeps only the
# names given as arguments, validates the whole batch, writes every value to a temporary file inside the
# credential directory (${GATEWAY_CRED_DIR:-/run/creds}, a root-owned mode 700 tmpfs) and renames the files
# into place only when the batch is whole, so a failure changes nothing. It never prints a value.
#
# The tests run it on the host's bash 3.2 with BSD tools; the gateway runs bash 5.2 with GNU coreutils.
class GatewayCredStoreTest < Minitest::Test
  SCRIPT = File.expand_path("../gateway/cred-store.sh", __dir__)
  GH = "github_pat_test_store_value".freeze
  OPENAI = "sk-test-store-openai".freeze
  MISTRAL = "test-store-mistral".freeze
  NAMES = %w[GH_TOKEN OPENAI_API_KEY MISTRAL_API_KEY].freeze

  def setup
    @workspace = Dir.mktmpdir("gateway-cred-store")
    @dir = File.join(@workspace, "creds")
    Dir.mkdir(@dir, 0o700)
    File.chmod(0o700, @dir)
    @scratch = File.join(@workspace, "tmp")
    Dir.mkdir(@scratch)
  end

  def teardown
    FileUtils.remove_entry(@workspace) if @workspace
  end

  def test_script_is_valid_bash
    _, stderr, status = Open3.capture3("bash", "-n", script)

    assert status.success?, stderr
  end

  def test_stores_each_value_byte_for_byte_with_mode_600_even_under_umask_022
    awkward = "line one\tline two with spaces éü  "
    stdout, stderr, status = store(NAMES, { "GH_TOKEN" => GH, "OPENAI_API_KEY" => awkward, "MISTRAL_API_KEY" => MISTRAL })

    assert status.success?, stderr
    assert_empty stdout
    assert_equal GH.b, File.binread(File.join(@dir, "GH_TOKEN"))
    assert_equal awkward.b, File.binread(File.join(@dir, "OPENAI_API_KEY"))
    assert_equal MISTRAL.b, File.binread(File.join(@dir, "MISTRAL_API_KEY"))
    NAMES.each { assert_equal 0o600, File.stat(File.join(@dir, _1)).mode & 0o777, _1 }
  end

  def test_stores_only_what_the_batch_names_and_keeps_the_other_values
    File.write(File.join(@dir, "GH_TOKEN"), "github_pat_test_previous")
    _, stderr, status = store(NAMES, { "OPENAI_API_KEY" => OPENAI })

    assert status.success?, stderr
    assert_equal "github_pat_test_previous", File.read(File.join(@dir, "GH_TOKEN")), "a name absent from the push keeps its value"
    assert_equal OPENAI, File.read(File.join(@dir, "OPENAI_API_KEY"))
    refute_path_exists File.join(@dir, "MISTRAL_API_KEY")
  end

  def test_replaces_the_previous_value
    File.write(File.join(@dir, "GH_TOKEN"), "github_pat_test_previous")
    _, stderr, status = store(%w[GH_TOKEN], { "GH_TOKEN" => GH })

    assert status.success?, stderr
    assert_equal GH, File.read(File.join(@dir, "GH_TOKEN"))
  end

  def test_a_symlink_planted_at_the_target_is_replaced_not_written_through
    outside = File.join(@workspace, "outside")
    File.write(outside, "untouched")
    File.symlink(outside, File.join(@dir, "GH_TOKEN"))
    _, stderr, status = store(%w[GH_TOKEN], { "GH_TOKEN" => GH })

    assert status.success?, stderr
    refute File.symlink?(File.join(@dir, "GH_TOKEN")), "the link was written through"
    assert_equal GH, File.read(File.join(@dir, "GH_TOKEN"))
    assert_equal "untouched", File.read(outside)
  end

  def test_leaves_no_temporary_file_behind_after_success_or_failure
    store(NAMES, { "GH_TOKEN" => GH, "OPENAI_API_KEY" => OPENAI })
    assert_equal %w[GH_TOKEN OPENAI_API_KEY], Dir.children(@dir).sort

    store(NAMES, { "MISTRAL_API_KEY" => MISTRAL }, raw: [ "OPENAI_API_KEY !!!not-base64!!!" ])
    assert_equal %w[GH_TOKEN OPENAI_API_KEY], Dir.children(@dir).sort
    assert_empty Dir.glob(File.join(@dir, ".*")).reject { %w[. ..].include?(File.basename(_1)) }, "a hidden temporary file was left"
  end

  def test_an_invalid_later_line_leaves_every_old_value_unchanged
    File.write(File.join(@dir, "GH_TOKEN"), "github_pat_test_old")
    File.write(File.join(@dir, "OPENAI_API_KEY"), "sk-test-old")
    before = snapshot

    _, stderr, status = store(NAMES, { "GH_TOKEN" => GH }, raw: [ "OPENAI_API_KEY #{Base64.strict_encode64(OPENAI)}", "MISTRAL_API_KEY ***" ])

    assert_equal 1, status.exitstatus
    assert_equal before, snapshot, "a failed batch must change nothing"
    assert_no_values stderr
  end

  def test_refuses_a_name_that_is_not_among_the_arguments
    assert_refused(%w[GH_TOKEN], { "OPENAI_API_KEY" => OPENAI }, name: "OPENAI_API_KEY")
  end

  def test_refuses_names_that_could_escape_the_directory_or_are_not_variable_shaped
    [ "../x", "../../etc/passwd", "gh_token", "1X", "A-B", "A B", "A/B", ".hidden" ].each do |name|
      stdout, stderr, status = store([ name, "GH_TOKEN" ], {}, raw: [ "#{name} #{Base64.strict_encode64(GH)}" ])

      assert_equal 1, status.exitstatus, name.inspect
      assert_empty stdout, name.inspect
      assert_no_values stderr
      assert_empty Dir.children(@dir), "#{name.inspect} wrote something"
    end
    refute_path_exists File.join(@workspace, "x")
  end

  def test_refuses_a_duplicate_name_in_the_batch
    _, stderr, status = store(%w[GH_TOKEN], {}, raw: [ "GH_TOKEN #{Base64.strict_encode64(GH)}", "GH_TOKEN #{Base64.strict_encode64(GH)}" ])

    assert_equal 1, status.exitstatus
    assert_empty Dir.children(@dir)
    assert_includes stderr, "GH_TOKEN"
    assert_no_values stderr
  end

  def test_refuses_bad_base64
    [ "!!!!", "abc", "a b c d", "YWJj=ZA==", "YWJjé" ].each do |encoded|
      _, stderr, status = store(%w[GH_TOKEN], {}, raw: [ "GH_TOKEN #{encoded}" ])

      assert_equal 1, status.exitstatus, encoded.inspect
      assert_empty Dir.children(@dir), encoded.inspect
      assert_includes stderr, "GH_TOKEN", encoded.inspect
    end
  end

  def test_refuses_an_empty_value
    [ "GH_TOKEN ", "GH_TOKEN" ].each do |line|
      _, stderr, status = store(%w[GH_TOKEN], {}, raw: [ line ])

      assert_equal 1, status.exitstatus, line.inspect
      assert_empty Dir.children(@dir), line.inspect
      assert_includes stderr, "GH_TOKEN", line.inspect
    end
  end

  def test_accepts_exactly_8_kib_and_refuses_one_byte_more
    _, stderr, status = store(%w[GH_TOKEN], { "GH_TOKEN" => "a" * 8192 })
    assert status.success?, stderr
    assert_equal 8192, File.size(File.join(@dir, "GH_TOKEN"))

    FileUtils.rm_f(File.join(@dir, "GH_TOKEN"))
    _, stderr, status = store(%w[GH_TOKEN], { "GH_TOKEN" => "a" * 8193 })
    assert_equal 1, status.exitstatus
    assert_empty Dir.children(@dir)
    assert_includes stderr, "GH_TOKEN"
    refute_includes stderr, "a" * 20
  end

  def test_refuses_without_arguments
    stdout, stderr, status = run_store([], batch({ "GH_TOKEN" => GH }))

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_empty Dir.children(@dir)
    assert_no_values stderr
  end

  def test_refuses_a_credential_directory_that_is_not_mode_700
    [ 0o750, 0o755, 0o770, 0o777, 0o500 ].each do |mode|
      File.chmod(mode, @dir)
      _, stderr, status = store(%w[GH_TOKEN], { "GH_TOKEN" => GH })
      File.chmod(0o700, @dir)

      assert_equal 1, status.exitstatus, mode.to_s(8)
      assert_empty Dir.children(@dir), mode.to_s(8)
      assert_no_values stderr
    end
  end

  def test_refuses_a_missing_credential_directory
    FileUtils.rmdir(@dir)
    _, stderr, status = store(%w[GH_TOKEN], { "GH_TOKEN" => GH })

    assert_equal 1, status.exitstatus
    refute_path_exists @dir
    assert_no_values stderr
  end

  def test_refuses_a_credential_directory_that_is_a_symlink
    real = File.join(@workspace, "real")
    Dir.mkdir(real, 0o700)
    FileUtils.rmdir(@dir)
    File.symlink(real, @dir)
    _, stderr, status = store(%w[GH_TOKEN], { "GH_TOKEN" => GH })

    assert_equal 1, status.exitstatus
    assert_empty Dir.children(real)
    assert_no_values stderr
  end

  # Framing (architect #8): a truncated stream must store nothing, whatever podman does with EOF.
  def test_refuses_a_batch_without_the_end_trailer
    _, stderr, status = run_store(NAMES, "GH_TOKEN #{Base64.strict_encode64(GH)}\n")

    assert_equal 1, status.exitstatus
    assert_empty Dir.children(@dir)
    assert_no_values stderr
  end

  def test_refuses_a_batch_whose_trailer_count_is_wrong
    [ 0, 1, 3, 99 ].each do |count|
      input = "GH_TOKEN #{Base64.strict_encode64(GH)}\nOPENAI_API_KEY #{Base64.strict_encode64(OPENAI)}\nEND #{count}\n"
      _, stderr, status = run_store(NAMES, input)

      assert_equal 1, status.exitstatus, "END #{count}"
      assert_empty Dir.children(@dir), "END #{count}"
      assert_no_values stderr
    end
  end

  def test_refuses_a_malformed_trailer
    [ "END\n", "END two\n", "END 1 extra\n" ].each do |tail|
      _, _, status = run_store(%w[GH_TOKEN], "GH_TOKEN #{Base64.strict_encode64(GH)}\n#{tail}")

      assert_equal 1, status.exitstatus, tail.inspect
      assert_empty Dir.children(@dir), tail.inspect
    end
  end

  # Critique 1: the count guarantees a whole batch, so the store never waits for EOF (podman exec -i may not pass it on).
  def test_stops_at_the_trailer_without_waiting_for_the_end_of_stdin
    reader, writer = IO.pipe
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    writer.write(batch({ "GH_TOKEN" => GH }))
    pid = Process.spawn({ "GATEWAY_CRED_DIR" => @dir, "TMPDIR" => @scratch }, "bash", script, "GH_TOKEN",
                        in: reader, out: File::NULL, err: File.join(@workspace, "stderr"))
    reader.close
    finished = nil
    waiter = Thread.new { finished = Process.wait2(pid).last }
    unless waiter.join(4)
      Process.kill("KILL", pid)
      waiter.join
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    status = finished
    writer.close

    assert status.success?, File.read(File.join(@workspace, "stderr"))
    assert_operator elapsed, :<, 1.5, "the store kept reading after END 1"
    assert_equal GH, File.read(File.join(@dir, "GH_TOKEN"))
  ensure
    writer&.close unless writer&.closed?
    reader&.close unless reader&.closed?
  end

  # Critique 6: a value with CR, LF or NUL is refused; only the NAME is reported.
  def test_refuses_a_value_containing_cr_lf_or_nul
    [ "ab\rcd", "ab\ncd", "ab\0cd", "line\n" ].each do |bad|
      File.write(File.join(@dir, "OPENAI_API_KEY"), "sk-test-old")
      before = snapshot
      stdout, stderr, status = store(NAMES, { "GH_TOKEN" => GH, "MISTRAL_API_KEY" => bad })

      assert_equal 1, status.exitstatus, bad.inspect
      assert_empty stdout
      assert_equal before, snapshot, "#{bad.inspect}: a refused batch must change nothing"
      assert_includes stderr, "MISTRAL_API_KEY", bad.inspect
      assert_no_values stderr
      refute_includes stderr, Base64.strict_encode64(bad)
    end
  end

  # Without a trailer an empty stream would count as an empty batch and succeed; a dropped connection must not.
  def test_refuses_an_empty_stream
    [ NAMES, %w[GH_TOKEN] ].each do |names|
      stdout, stderr, status = run_store(names, "")

      assert_equal 1, status.exitstatus, names.inspect
      assert_empty stdout
      assert_empty Dir.children(@dir)
      assert_includes stderr, "END"
    end
  end

  def test_refuses_to_run_without_names_even_for_an_empty_batch
    _, stderr, status = run_store([], "END 0\n")

    assert_equal 1, status.exitstatus
    assert_includes stderr, "usage"
  end

  # An argument that merely contains an allowed name after a space must not widen the allowlist.
  def test_refuses_an_argument_that_is_not_a_single_name
    [ "FOO GH_TOKEN", "FOO  GH_TOKEN", "gh_token", "GH_TOKEN\nFOO" ].each do |argument|
      stdout, stderr, status = run_store([ argument ], "GH_TOKEN #{Base64.strict_encode64(GH)}\nEND 1\n")

      assert_equal 1, status.exitstatus, argument.inspect
      assert_empty stdout
      assert_empty Dir.children(@dir), argument.inspect
      assert_includes stderr, "not a credential name"
      assert_no_values stderr
    end
  end

  # mv would move a temporary file into a directory planted at the target instead of failing.
  def test_refuses_a_directory_planted_at_the_target_and_changes_nothing
    File.write(File.join(@dir, "OPENAI_API_KEY"), "sk-test-old")
    Dir.mkdir(File.join(@dir, "GH_TOKEN"))
    before = Dir.children(@dir).sort

    _, stderr, status = store(NAMES, { "GH_TOKEN" => GH, "OPENAI_API_KEY" => OPENAI })

    assert_equal 1, status.exitstatus
    assert_includes stderr, "GH_TOKEN is a directory"
    assert_equal before, Dir.children(@dir).sort
    assert_empty Dir.children(File.join(@dir, "GH_TOKEN")), "a temporary file was moved into the directory"
    assert_equal "sk-test-old", File.read(File.join(@dir, "OPENAI_API_KEY"))
  end

  # Where the decoded value lives while it is being decoded: a stub base64 lists the credential directory
  # at that moment. (BSD mktemp falls back to a system directory, so TMPDIR alone proves nothing on the host.)
  def test_decodes_into_a_hidden_temporary_file_inside_the_credential_directory
    bin = File.join(@workspace, "bin")
    log = File.join(@workspace, "listing")
    Dir.mkdir(bin)
    real = `command -v base64`.strip
    File.write(File.join(bin, "base64"), "#!/bin/bash\nls -A \"$GATEWAY_CRED_DIR\" >> #{log.shellescape}\nexec #{real.shellescape} \"$@\"\n")
    File.chmod(0o755, File.join(bin, "base64"))

    _, stderr, status = Open3.capture3(
      { "GATEWAY_CRED_DIR" => @dir, "TMPDIR" => @scratch, "PATH" => "#{bin}:#{ENV.fetch("PATH")}" },
      "bash", script, "GH_TOKEN", stdin_data: batch({ "GH_TOKEN" => GH })
    )

    assert status.success?, stderr
    assert_match(/^\.GH_TOKEN\.\w{6}$/, File.read(log), "the decoded value was not in a hidden file of the credential directory")
  end

  # Architect #7: a value must never pass through /tmp, so mktemp may not fall back to TMPDIR.
  def test_uses_no_temporary_directory_outside_the_credential_directory
    store(NAMES, { "GH_TOKEN" => GH, "OPENAI_API_KEY" => OPENAI })
    store(NAMES, { "MISTRAL_API_KEY" => MISTRAL }, raw: [ "GH_TOKEN ***" ])

    assert_empty Dir.children(@scratch), "TMPDIR received #{Dir.children(@scratch)}"
  end

  def test_never_prints_a_value_on_success_or_failure
    outputs = [
      store(NAMES, { "GH_TOKEN" => GH, "OPENAI_API_KEY" => OPENAI }),
      store(%w[GH_TOKEN], { "OPENAI_API_KEY" => OPENAI }),
      store(%w[GH_TOKEN], { "GH_TOKEN" => "" }),
      store(%w[GH_TOKEN], {}, raw: [ "GH_TOKEN #{Base64.strict_encode64(GH)}", "GH_TOKEN #{Base64.strict_encode64(OPENAI)}" ])
    ]

    outputs.each { |stdout, stderr,| assert_no_values stdout + stderr }
  end

  def test_default_directory_is_where_the_gateway_mounts_the_tmpfs
    flunk "sandbox_network.rb is not implemented yet: #{HELPER_LOAD_ERROR.message}" if defined?(HELPER_LOAD_ERROR)
    arguments = SandboxNetwork.gateway_run_args("10.89.7.2", "fingerprint", "/state")
    tmpfs = arguments.each_cons(2).find { |flag, value| flag == "--tmpfs" && value.start_with?("/run/creds") }&.last
    default = File.read(script)[/\$\{GATEWAY_CRED_DIR:-([^}]+)\}/, 1]

    assert tmpfs, "gateway_run_args has no --tmpfs for the credential directory: #{arguments}"
    assert_equal tmpfs.split(":").first, default
  end

  # Architect #7: the gateway has bash 5.2 and GNU tools, the tests bash 3.2 and BSD tools.
  def test_script_sticks_to_what_bash_3_2_and_both_toolsets_offer
    text = File.read(script).lines.reject { _1.lstrip.start_with?("#") }.join

    refute_match(/\b(?:declare|local|typeset)\s+-[a-zA-Z]*A/, text, "associative arrays need bash 4")
    refute_match(/\bstat\b/, text, "stat has no common flags")
    refute_match(/\bmapfile\b|\breadarray\b|\$\{[A-Za-z_]+(?:,,|\^\^)\}/, text, "bash 4 features")
    assert_match(/find\s+"?\$\{?\w+\}?"?\s+-maxdepth 0 -perm 700/, text, "the directory mode is checked with find -perm")
    assert_match(/\[\[\s+-O\b/, text, "the directory owner is checked with -O")
    assert_match(/\bwc -c\b/, text, "sizes are measured with wc -c")
  end

  def test_script_decodes_with_base64_and_validates_the_input_before_decoding
    text = File.read(script)

    assert_match(/=~/, text, "base64 is validated with a bash regex")
    assert_match(/\bbase64\b/, text)
  end

  private

  def script
    flunk "#{SCRIPT} does not exist yet" unless File.file?(SCRIPT)
    SCRIPT
  end

  # "NAME BASE64" lines for the hash, extra raw lines, then the END trailer counting every line.
  def batch(values, raw: [])
    lines = values.map { |name, value| "#{name} #{Base64.strict_encode64(value)}" } + raw
    "#{lines.join("\n")}#{"\n" unless lines.empty?}END #{lines.size}\n"
  end

  def store(names, values, raw: [])
    run_store(names, batch(values, raw: raw))
  end

  # Under umask 022, with TMPDIR pointing at a directory that must stay empty.
  def run_store(names, input)
    Open3.capture3(
      { "GATEWAY_CRED_DIR" => @dir, "TMPDIR" => @scratch },
      "bash", "-c", 'umask 022; exec bash "$0" "$@"', script, *names, stdin_data: input
    )
  end

  def assert_refused(names, values, name:)
    stdout, stderr, status = store(names, values)

    assert_equal 1, status.exitstatus
    assert_empty stdout
    assert_empty Dir.children(@dir)
    assert_includes stderr, name
    assert_no_values stderr
  end

  def snapshot
    Dir.children(@dir).sort.to_h { [ _1, File.binread(File.join(@dir, _1)) ] }
  end

  # Neither a plain value nor its base64 form may appear in output.
  def assert_no_values(text)
    [ GH, OPENAI, MISTRAL, "github_pat_test_old", "sk-test-old" ].each do |value|
      refute_includes text, value
      refute_includes text, Base64.strict_encode64(value)
    end
  end
end
