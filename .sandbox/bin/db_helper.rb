begin
  gem 'dry-cli', '~> 1.1'
  gem 'sqlite3', '>= 2.1'
rescue Gem::MissingSpecError => e
  abort "Error: #{e.message}. Run: gem install dry-cli sqlite3"
end

require 'dry/cli'
require 'fileutils'
require 'json'
require 'open3'
require 'rubygems/package'
require 'shellwords'
require 'socket'
require 'sqlite3'
require 'tempfile'

module DbHelper
  BRANCH_PATTERN = %r{\A(?:feat|fix|refactor|chore)/gh-\d+(?:-[a-z0-9]+)*\z}
  IDENTIFIER_PATTERN = /\A(?:GH-\d+|scratch-\d{14}-\d+)\z/
  PROFILE_PATTERN = /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/
  # pipelines-sandbox-* container and network names belong to the egress gateway.
  RESERVED_PROFILES = %w[sandbox].freeze
  CONTAINER_STATUSES = %w[created active finished].freeze
  # The one agent box per worktree; legacy per-profile rows keep their own names.
  DEV_PROFILE = 'dev'
  # Must match wt-init and sandbox-image.
  SANDBOX_ARCH = 'amd64'

  LABEL_BRANCH_TYPES = {
    'bug' => 'fix',
    'refactor' => 'refactor',
    'documentation' => 'chore',
    'chore' => 'chore'
  }.freeze
  BRANCH_SLUG_LENGTH = 50

  # Starts above 3000 because a host-side dev server usually already listens
  # there, and a container cannot be reached on a port the host has taken.
  SANDBOX_PORT_RANGE = (3001..3099).freeze

  class Error < StandardError; end

  module Database
    SCHEMA = <<~SQL
      CREATE TABLE IF NOT EXISTS issues (
        number INTEGER PRIMARY KEY,
        title TEXT NOT NULL,
        state TEXT NOT NULL,
        branch TEXT NOT NULL,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
      );

      CREATE TABLE IF NOT EXISTS worktrees (
        identifier TEXT PRIMARY KEY,
        worktree_path TEXT NOT NULL,
        ticket TEXT,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
      );

      CREATE INDEX IF NOT EXISTS index_worktrees_on_worktree_path
        ON worktrees(worktree_path);

      CREATE TABLE IF NOT EXISTS sandbox_containers (
        identifier TEXT NOT NULL,
        profile TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'created' CHECK(status IN ('created', 'active', 'finished')),
        host_port INTEGER,
        created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        updated_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
        PRIMARY KEY (identifier, profile)
      );

      CREATE INDEX IF NOT EXISTS index_sandbox_containers_on_identifier
        ON sandbox_containers(identifier);

      CREATE UNIQUE INDEX IF NOT EXISTS index_sandbox_containers_on_host_port
        ON sandbox_containers(host_port) WHERE host_port IS NOT NULL;
    SQL

    module_function

    def open
      database = SQLite3::Database.new(database_path)
      database.busy_timeout = 5_000
      database.execute_batch(SCHEMA)
      database
    end

    def database_path
      ENV.fetch(
        'DB_HELPER_DATABASE_PATH',
        File.join(File.dirname(File.realpath(__FILE__)), 'sandbox.sqlite')
      )
    end
  end

  module Container
    module_function

    def validate_identifier(identifier)
      return identifier if identifier.match?(IDENTIFIER_PATTERN)

      raise Error, "Invalid sandbox identifier: #{identifier}"
    end

    def validate_profile(profile)
      raise Error, "Invalid sandbox profile: #{profile}" unless profile.match?(PROFILE_PATTERN)
      raise Error, "Sandbox profile #{profile} is reserved for the egress gateway" if RESERVED_PROFILES.include?(profile)

      profile
    end

    def validate_status(status)
      return status if CONTAINER_STATUSES.include?(status)

      raise Error, "Status must be one of: #{CONTAINER_STATUSES.join(', ')}."
    end

    # Shared by wt-init, wt-recreate and cleanup so all three target the exact same per-box volumes.
    def box_volumes(container_name)
      unless container_name.match?(/\Apipelines-[a-z0-9]+(?:-[a-z0-9]+)*\z/)
        raise Error, "Invalid sandbox container name: #{container_name}"
      end

      [
        "#{container_name}-bundle-#{SANDBOX_ARCH}",
        "#{container_name}-node-modules-#{SANDBOX_ARCH}",
        "#{container_name}-home"
      ]
    end

    def not_registered_error(identifier, profile)
      Error.new("No sandbox container is registered for #{identifier} (#{profile}). Run wt-init first.")
    end
  end

  module Worktree
    module_function

    def primary_repo_root
      root = ENV.fetch(
        'DB_HELPER_REPO_ROOT',
        File.expand_path('../..', File.dirname(File.realpath(__FILE__)))
      )
      File.realpath(root)
    end

    def registered?(worktree_path)
      output, status = Open3.capture2(
        'git', 'worktree', 'list', '--porcelain',
        chdir: primary_repo_root
      )
      raise Error, 'Could not list Git worktrees.' unless status.success?

      output.each_line.any? do |line|
        path = line.delete_prefix('worktree ').chomp
        line.start_with?('worktree ') && File.expand_path(path) == File.expand_path(worktree_path)
      end
    end

    def worktrees_dir
      File.join(primary_repo_root, '.sandbox', 'worktrees')
    end

    # The agent writes to its worktree, so symlinks, forged .git files, or paths
    # outside .sandbox/worktrees must never be trusted as real clones or worktrees.
    def classify(path)
      return :missing unless File.symlink?(path) || File.exist?(path)
      return :refuse if File.symlink?(path) || !File.directory?(path)
      return :refuse unless contained?(path)
      return :legacy if registered?(path)

      git_dir = File.join(path, '.git')
      real_git_dir = File.directory?(git_dir) && !File.symlink?(git_dir) && File.file?(File.join(git_dir, 'HEAD'))
      real_git_dir ? :clone : :refuse
    end

    def contained?(path)
      return false unless File.directory?(worktrees_dir)

      File.realpath(File.dirname(path)) == File.realpath(worktrees_dir)
    end

    def remove(worktree_path)
      success = system(
        'git', 'worktree', 'remove', '--force', worktree_path,
        chdir: primary_repo_root
      )
      raise Error, "Could not remove Git worktree: #{worktree_path}" unless success
    end

    def prune
      success = system('git', 'worktree', 'prune', chdir: primary_repo_root)
      raise Error, 'Could not prune Git worktrees.' unless success
    end
  end

  # What a person types to name a worktree, turned into its registry identifier: GH-42, 42, #42 or an
  # issue URL; scratch-<timestamp>-<n> or the bare <timestamp>-<n> wt-init prints; or, looked up in
  # the registry, the clone's folder name or a box name (`podman ps`). Only registry rows are matched,
  # so a name never reaches a path the registry does not already hold.
  module WorktreeName
    SCRATCH_SUFFIX = /\A\d{14}-\d+\z/

    module_function

    def resolve(database, name)
      return name if name.match?(IDENTIFIER_PATTERN)
      return "scratch-#{name}" if name.match?(SCRATCH_SUFFIX)

      Issue.parse(name) || registered(database, name) || raise(Error, unknown(database, name))
    end

    def registered(database, name)
      database.execute('SELECT identifier, worktree_path FROM worktrees;').find do |identifier, path|
        folder = File.basename(path)
        profiles = database.execute('SELECT profile FROM sandbox_containers WHERE identifier = ?;', [ identifier ]).flatten
        name == folder || (profiles | [ DEV_PROFILE ]).any? { |profile| name == "pipelines-#{profile}-#{folder}" }
      end&.first
    end

    def unknown(database, name)
      known = database.execute('SELECT identifier FROM worktrees ORDER BY identifier;').flatten
      "No sandbox worktree matches #{name}. Name one by issue (42, #42, GH-42 or an issue URL), scratch name " \
        "(scratch-<timestamp>-<n> or just <timestamp>-<n>), clone folder under .sandbox/worktrees, or box name " \
        "(pipelines-<profile>-<folder>). Registered: #{known.empty? ? 'none' : known.join(', ')}."
    end
  end

  # Agent transcripts on a box's home volume (/root), which goes with the box: where Claude Code and
  # Pi save them in the dev image (CLAUDE_CONFIG_DIR, PI_CODING_AGENT_DIR). `podman cp` streams a
  # directory as a tar and also reads a stopped box. The agent wrote these files, so only regular
  # files at plain relative paths are written, each new, under a directory made for this copy.
  module Sessions
    AGENT_DIRS = { 'claude' => '/root/.claude/projects', 'pi' => '/root/.pi/agent/sessions' }.freeze
    REGULAR_FILE = [ '0', "\0" ].freeze

    module_function

    def root
      ENV.fetch('SANDBOX_SESSIONS_DIR') do
        File.join(ENV.fetch('XDG_DATA_HOME', File.join(Dir.home, '.local', 'share')), 'pipelines-sandbox', 'sessions')
      end
    end

    # Returns how many files were saved under destination/<agent>/.
    def save(box, destination)
      AGENT_DIRS.sum { |agent, dir| save_agent(box, dir, File.join(destination, agent)) }
    end

    def save_agent(box, dir, destination)
      Tempfile.create([ 'sessions', '.tar' ], binmode: true) do |archive|
        Tempfile.create('podman-cp') do |error|
          next if system('podman', 'cp', "#{box}:#{dir}", '-', out: archive, err: error)

          message = File.read(error.path)
          return 0 if message.include?('could not be found')

          raise Error, "Could not copy #{dir} out of #{box}: #{message.strip}"
        end
        archive.rewind
        extract(archive, destination)
      end
    end

    def extract(archive, destination)
      long_name = nil
      Gem::Package::TarReader.new(archive).sum do |entry|
        case entry.header.typeflag
        when 'x' then long_name = pax_path(entry.read.to_s) || long_name
        when 'L' then long_name = entry.read.to_s.delete("\0")
        when *REGULAR_FILE
          relative = relative_path(long_name || entry.full_name)
          long_name = nil
          next 0 unless relative

          write(File.join(destination, relative), entry)
          next 1
        else long_name = nil
        end
        0
      end
    end

    # The archive's top directory is the agent directory itself; the rest must be plain names.
    def relative_path(name)
      parts = name.split('/', -1).drop(1)
      return if parts.empty? || parts.any? { |part| [ '', '.', '..' ].include?(part) }

      File.join(*parts)
    end

    def write(path, entry)
      FileUtils.mkdir_p(File.dirname(path))
      File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600) { |file| IO.copy_stream(entry, file) }
    end

    # A pax extended header: "<length> <key>=<value>\n" records; only the path matters here.
    def pax_path(body)
      until body.empty?
        length = body[/\A\d+/].to_i
        return if length.zero?

        key, value = body.byteslice(0, length).split(' ', 2).last.to_s.chomp.split('=', 2)
        return value if key == 'path'

        body = body.byteslice(length..).to_s
      end
    end
  end

  module Issue
    module_function

    def normalize(issue)
      parse(issue) or raise Error, 'Issue must be a GitHub issue number (42, #42, GH-42) or an issue URL.'
    end

    def parse(issue)
      number = issue[/\A(?:#|gh-)?(\d+)\z/i, 1] || issue[%r{\Ahttps://github\.com/[^/]+/[^/]+/issues/(\d+)(?:[/?#].*)?\z}, 1]
      "GH-#{number}" if number
    end

    def number(identifier)
      Integer(identifier.delete_prefix('GH-'))
    end

    def fetch(number)
      output, error, status = Open3.capture3(
        'gh', 'issue', 'view', number.to_s, '--json', 'number,title,state,labels',
        chdir: Worktree.primary_repo_root
      )
      raise Error, "Could not fetch GitHub issue ##{number}: #{error.strip}" unless status.success?

      JSON.parse(output)
    end

    def branch_for(issue)
      labels = issue.fetch('labels').map { |label| label.fetch('name').downcase }
      type = LABEL_BRANCH_TYPES.find { |label, _type| labels.include?(label) }&.last || 'feat'
      slug = slugify(issue.fetch('title'))

      [ "#{type}/gh-#{issue.fetch('number')}", slug ].reject(&:empty?).join('-')
    end

    def slugify(title)
      slug = title.gsub(%r{https?://\S+}, ' ')
                  .unicode_normalize(:nfkd)
                  .encode('ASCII', invalid: :replace, undef: :replace, replace: '')
                  .downcase
                  .gsub(/[^a-z0-9]+/, '-')
                  .delete_prefix('-')
                  .delete_suffix('-')
      return slug if slug.length <= BRANCH_SLUG_LENGTH

      truncated = slug[0, BRANCH_SLUG_LENGTH + 1]
      truncated[0, truncated.rindex('-') || BRANCH_SLUG_LENGTH].delete_suffix('-')
    end
  end

  module Commands
    extend Dry::CLI::Registry

    class IssueToBranch < Dry::CLI::Command
      UPSERT_ISSUE = <<~SQL
        INSERT INTO issues (number, title, state, branch)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(number) DO UPDATE SET
          title = excluded.title,
          state = excluded.state,
          branch = excluded.branch,
          updated_at = CURRENT_TIMESTAMP;
      SQL

      desc 'Resolve and cache a branch name for a GitHub issue'

      argument :issue, required: true, desc: 'Issue number, GH-<number>, or issue URL'

      def call(issue:, **)
        number = Issue.number(Issue.normalize(issue))
        database = Database.open
        puts cached_branch(database, number) || fetch_branch(database, number)
      ensure
        database&.close
      end

      private

      def cached_branch(database, number)
        branch = database.get_first_value('SELECT branch FROM issues WHERE number = ? LIMIT 1;', [ number ])
        branch if branch&.match?(BRANCH_PATTERN)
      end

      def fetch_branch(database, number)
        details = Issue.fetch(number)
        branch = Issue.branch_for(details)
        raise Error, "Derived an invalid branch name: #{branch}" unless branch.match?(BRANCH_PATTERN)

        database.execute(UPSERT_ISSUE, [ number, details.fetch('title'), details.fetch('state'), branch ])
        branch
      end
    end

    class RegisterWorktree < Dry::CLI::Command
      UPSERT_WORKTREE = <<~SQL
        INSERT INTO worktrees (identifier, worktree_path, ticket)
        VALUES (?, ?, ?)
        ON CONFLICT(identifier) DO UPDATE SET
          worktree_path = excluded.worktree_path,
          ticket = excluded.ticket,
          updated_at = CURRENT_TIMESTAMP;
      SQL

      desc 'Register a sandbox worktree for an issue or scratch name, independent of any profile'

      argument :identifier, required: false, desc: 'GH-<number> or generated scratch name'
      argument :worktree_path, required: false, desc: 'Git worktree path'
      option :ticket, type: :string, desc: 'GitHub issue identifier (GH-<number>)'
      option :remove, type: :string, desc: 'Remove the worktree mapping (and its sandbox containers) for a worktree path'

      def call(identifier: nil, worktree_path: nil, ticket: nil, remove: nil, **)
        if remove
          if identifier || worktree_path || ticket
            raise Error, '--remove cannot be combined with registration arguments.'
          end

          remove_worktree_mapping(remove)
        else
          register_worktree_mapping(identifier, worktree_path, ticket)
        end
      end

      private

      def register_worktree_mapping(identifier, worktree_path, ticket)
        raise Error, 'Registration requires an identifier and a worktree path.' unless identifier && worktree_path

        identifier = Container.validate_identifier(identifier)
        worktree_path = File.realpath(worktree_path)
        raise Error, 'Ticket must match the registry identifier.' if ticket && ticket != identifier

        database = Database.open
        database.execute(UPSERT_WORKTREE, [ identifier, worktree_path, ticket ])
      ensure
        database&.close
      end

      def remove_worktree_mapping(worktree_path)
        worktree_path = File.exist?(worktree_path) ? File.realpath(worktree_path) : File.expand_path(worktree_path)
        database = Database.open
        identifiers = database.execute('SELECT identifier FROM worktrees WHERE worktree_path = ?;', [ worktree_path ]).flatten
        identifiers.each do |identifier|
          database.execute('DELETE FROM sandbox_containers WHERE identifier = ?;', [ identifier ])
        end
        database.execute('DELETE FROM worktrees WHERE worktree_path = ?;', [ worktree_path ])
      ensure
        database&.close
      end
    end

    class GetWorktree < Dry::CLI::Command
      SELECT_WORKTREE = "SELECT identifier, worktree_path, COALESCE(ticket, '') FROM worktrees"

      desc 'Get a registered sandbox worktree'

      argument :identifier, required: false, desc: 'GH-<number> or generated scratch name'
      option :worktree, type: :string, desc: 'Find the worktree by its path'
      option :latest, type: :boolean, default: false, desc: 'Get the most recently registered worktree'
      option :volumes, type: :string,
                       desc: 'Print the per-box volumes (bundle, node_modules, Claude home; tab-separated) of the worktree\'s container for this profile'

      def call(identifier: nil, worktree: nil, latest: false, volumes: nil, **)
        if [ identifier, worktree, latest ].count { |lookup| lookup } != 1
          raise Error, 'Provide exactly one of an identifier, --worktree, or --latest.'
        end

        database = Database.open
        record, missing_mapping = find_record(database, identifier, worktree)
        raise Error, "No sandbox worktree is registered for #{missing_mapping}. Run wt-init first." unless record

        ensure_clone(record)
        if volumes
          profile = Container.validate_profile(volumes)
          puts Container.box_volumes("pipelines-#{profile}-#{File.basename(record[1])}").join("\t")
        else
          puts record.join("\t")
        end
      ensure
        database&.close
      end

      private

      # Only a standalone clone is handed out. A path an agent could have
      # forged, or a pre-#340 linked worktree, is refused here so wt-attach and
      # wt-recreate need no checks of their own.
      def ensure_clone(record)
        identifier, path, = record
        case Worktree.classify(path)
        when :clone then nil
        when :legacy
          raise Error, "#{identifier} is a legacy linked worktree (#{path}). Push its branch, run wt-remove " \
                       "or `git worktree remove` it, then run wt-init again."
        when :missing then raise Error, "Registered worktree no longer exists: #{path}"
        else raise Error, "Refusing #{identifier}: #{path} is not a sandbox clone directly under .sandbox/worktrees."
        end
      end

      def find_record(database, identifier, worktree)
        if identifier
          identifier = WorktreeName.resolve(database, identifier)
          [ database.get_first_row("#{SELECT_WORKTREE} WHERE identifier = ? LIMIT 1;", [ identifier ]), identifier ]
        elsif worktree
          worktree = File.realpath(worktree)
          [ database.get_first_row("#{SELECT_WORKTREE} WHERE worktree_path = ? LIMIT 1;", [ worktree ]), worktree ]
        else
          latest = database.get_first_row("#{SELECT_WORKTREE} ORDER BY updated_at DESC, rowid DESC LIMIT 1;")
          [ latest, 'the latest worktree' ]
        end
      end
    end

    class RegisterContainer < Dry::CLI::Command
      UPSERT_CONTAINER = <<~SQL
        INSERT INTO sandbox_containers (identifier, profile)
        VALUES (?, ?)
        ON CONFLICT(identifier, profile) DO UPDATE SET updated_at = CURRENT_TIMESTAMP;
      SQL

      desc 'Register (or touch) the sandbox container lifecycle row for a worktree profile'

      argument :identifier, required: true, desc: 'GH-<number> or generated scratch name'
      argument :profile, required: false, default: DEV_PROFILE, desc: 'Sandbox profile name (default: dev)'

      def call(identifier:, profile: DEV_PROFILE, **)
        identifier = Container.validate_identifier(identifier)
        profile = Container.validate_profile(profile)

        database = Database.open
        unless database.get_first_value('SELECT 1 FROM worktrees WHERE identifier = ? LIMIT 1;', [ identifier ])
          raise Error, "No sandbox worktree is registered for #{identifier}. Run wt-init first."
        end

        database.execute(UPSERT_CONTAINER, [ identifier, profile ])
      ensure
        database&.close
      end
    end

    class GetContainerStatus < Dry::CLI::Command
      SELECT_STATUS = 'SELECT status FROM sandbox_containers WHERE identifier = ? AND profile = ? LIMIT 1;'

      desc 'Get the current lifecycle status for a sandbox container'

      argument :identifier, required: true, desc: 'GH-<number> or generated scratch name'
      option :profile, type: :string, default: DEV_PROFILE, desc: 'Sandbox profile name (default: dev)'

      def call(identifier:, profile: DEV_PROFILE, **)
        identifier = Container.validate_identifier(identifier)
        profile = Container.validate_profile(profile)
        database = Database.open
        status = database.get_first_value(SELECT_STATUS, [ identifier, profile ])
        raise Container.not_registered_error(identifier, profile) unless status

        puts status
      ensure
        database&.close
      end
    end

    class UpdateContainerStatus < Dry::CLI::Command
      UPDATE_STATUS = 'UPDATE sandbox_containers SET status = ?, updated_at = CURRENT_TIMESTAMP ' \
                      'WHERE identifier = ? AND profile = ?;'

      desc 'Update the lifecycle status for a sandbox container'

      argument :identifier, required: true, desc: 'GH-<number> or generated scratch name'
      argument :status, required: true, desc: 'created, active, or finished'
      option :profile, type: :string, default: DEV_PROFILE, desc: 'Sandbox profile name (default: dev)'

      def call(identifier:, status:, profile: DEV_PROFILE, **)
        identifier = Container.validate_identifier(identifier)
        status = Container.validate_status(status)
        profile = Container.validate_profile(profile)
        database = Database.open
        database.execute(UPDATE_STATUS, [ status, identifier, profile ])
        raise Container.not_registered_error(identifier, profile) if database.changes.zero?
      ensure
        database&.close
      end
    end

    class ContainerPort < Dry::CLI::Command
      SELECT_HOST_PORT = 'SELECT host_port FROM sandbox_containers WHERE identifier = ? AND profile = ? LIMIT 1;'

      desc 'Get the host port forwarded to a sandbox container, allocating one on first use'

      argument :identifier, required: true, desc: 'GH-<number> or generated scratch name'
      option :profile, type: :string, default: DEV_PROFILE, desc: 'Sandbox profile name (default: dev)'

      def call(identifier:, profile: DEV_PROFILE, **)
        identifier = Container.validate_identifier(identifier)
        profile = Container.validate_profile(profile)
        database = Database.open
        record = database.get_first_row(SELECT_HOST_PORT, [ identifier, profile ])
        raise Container.not_registered_error(identifier, profile) unless record

        puts record.first || assign_port(database, identifier, profile)
      ensure
        database&.close
      end

      private

      def assign_port(database, identifier, profile)
        host_port = allocate_port(database)
        database.execute(
          'UPDATE sandbox_containers SET host_port = ?, updated_at = CURRENT_TIMESTAMP ' \
            'WHERE identifier = ? AND profile = ?;',
          [ host_port, identifier, profile ]
        )
        host_port
      end

      # The allocation is stored, so a container keeps the same port across
      # restarts and the URL stays stable.
      def allocate_port(database)
        reserved = database.execute(
          'SELECT host_port FROM sandbox_containers WHERE host_port IS NOT NULL;'
        ).flatten

        candidate = SANDBOX_PORT_RANGE.find { |port| !reserved.include?(port) && bindable?(port) }
        return candidate if candidate

        raise Error, 'No free host port between ' \
          "#{SANDBOX_PORT_RANGE.first} and #{SANDBOX_PORT_RANGE.last} for sandbox forwarding."
      end

      # A port held by something outside this registry -- a host dev server,
      # an unrelated tool -- would make `podman run --publish` fail at launch,
      # so skip it here instead of storing a port that cannot bind.
      def bindable?(port)
        server = TCPServer.new('127.0.0.1', port)
        true
      rescue Errno::EADDRINUSE, Errno::EACCES
        false
      ensure
        server&.close
      end
    end

    # Removal of one worktree's boxes, volumes, clone and registry rows, shared by
    # cleanup_finished, remove_worktree (wt-remove) and cleanup_stale (wt-cleanup).
    module CleanupSupport
      # Also matches unsuffixed/arch-less volumes from older launches while never
      # matching legacy shared volumes (whose names don't start with a container name).
      BOX_VOLUME_SUFFIX = /-(?:bundle|node-modules)(?:-(?:amd64|arm64))?\z|-home\z/
      # Agent image tags of every profile; the egress gateway image is not one.
      AGENT_IMAGE_PATTERN = /\A(?:localhost\/)?pipelines-[a-z0-9-]+-agent(?:-(?:amd64|arm64))?:[^:\s]+\z/

      private

      def cleanup_container(container_name)
        if system('podman', 'container', 'exists', container_name)
          puts "Removing sandbox container: #{container_name}"
          success = system('podman', 'container', 'rm', '--force', container_name)
          raise Error, "Could not remove sandbox container: #{container_name}" unless success
        end
        # Also when the container is already gone, so a retried cleanup still frees them.
        cleanup_volumes(container_name)
      end

      def cleanup_volumes(container_name)
        podman_lines('volume', 'ls', '--format', '{{.Name}}').each do |volume|
          next unless volume.start_with?(container_name) &&
                      volume.delete_prefix(container_name).match?(/\A#{BOX_VOLUME_SUFFIX}/o)

          puts "Removing sandbox volume: #{volume}"
          raise Error, "Could not remove sandbox volume: #{volume}" unless system('podman', 'volume', 'rm', volume, out: File::NULL)
        end
      end

      # A concurrent wt-init that just built an image without starting its
      # container yet can lose it here; that wt-init fails safely and a retry rebuilds.
      def remove_unused_agent_images
        tags = begin
          podman_lines('image', 'list', '--format', '{{.Repository}}:{{.Tag}}')
        rescue Error => e
          warn "#{e.message}; skipping unused image cleanup."
          return
        end
        tags.grep(AGENT_IMAGE_PATTERN).each do |tag|
          users = podman_lines('container', 'list', '--all', '--filter', "ancestor=#{tag}", '--format', '{{.Names}}')
          if users.any?
            puts "Keeping image still used by #{users.join(',')}: #{tag}"
          elsif system('podman', 'image', 'rm', tag, out: File::NULL)
            puts "Removed unused sandbox image: #{tag}"
          else
            warn "Could not remove sandbox image: #{tag}"
          end
        end
      end

      def podman_lines(*arguments)
        output, status = Open3.capture2('podman', *arguments)
        raise Error, "podman #{arguments.first(2).join(' ')} failed" unless status.success?

        output.lines(chomp: true).reject(&:empty?)
      end

      # Never runs git in a clone: its config and hooks belong to the agent.
      def cleanup_worktree(database, identifier, worktree_path)
        kind = Worktree.classify(worktree_path)
        case kind
        when :clone
          warn_unpushed(database, identifier, worktree_path)
          puts "Removing sandbox clone: #{worktree_path}"
          return :refuse unless remove_clone(worktree_path)
        when :legacy
          puts "Removing Git worktree: #{worktree_path}"
          Worktree.remove(worktree_path)
        when :refuse
          warn "Skipping #{identifier}: refusing to remove #{worktree_path}, " \
               'which is not a clone or linked worktree directly under .sandbox/worktrees.'
        end
        kind
      end

      # An agent may have left directories nobody can enter (mode 000), which
      # would stop the removal halfway.
      def remove_clone(path)
        make_removable(path)
        FileUtils.remove_entry_secure(path)
        true
      rescue SystemCallError => e
        warn "Skipping removal of #{path} (could not remove it: #{e.message}); " \
             "fix its permissions and run `rm -rf #{Shellwords.escape(path)}`, then forget it with " \
             "`.sandbox/bin/db_helper register_worktree --remove=#{Shellwords.escape(path)}`."
        false
      end

      def make_removable(path)
        return unless File.lstat(path).directory?

        add_owner_access(path)
        Dir.each_child(path) { |child| make_removable(File.join(path, child)) }
      end

      # Never follows a symlink swapped in after the lstat.
      def add_owner_access(path)
        mode = File.lstat(path).mode | 0o700
        File.lchmod(mode, path)
      rescue NotImplementedError
        File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.chmod(mode) if file.stat.directory? }
      end

      # Reads ref files directly instead of running git because the clone's
      # git config and hooks are agent-controlled.
      def warn_unpushed(database, identifier, clone)
        branch = unpushed_branch(database, identifier, clone) or return

        puts "Warning: unpushed commits on branch #{branch} are removed with the clone #{clone}."
      end

      # The branch whose commits would be lost with the clone, or nil. A branch
      # with no pushed copy (every scratch branch) only counts once it has moved
      # past origin/main, so a fresh one holds no work.
      def unpushed_branch(database, identifier, clone)
        branch = branch_of(database, identifier)
        local = read_ref(clone, "refs/heads/#{branch}")
        return if local.nil?

        remote = read_ref(clone, "refs/remotes/origin/#{branch}")
        return if local == remote
        return if remote.nil? && local == read_ref(clone, 'refs/remotes/origin/main')

        branch
      end

      def branch_pushed?(database, identifier, clone)
        !read_ref(clone, "refs/remotes/origin/#{branch_of(database, identifier)}").nil?
      end

      def container_name_for(profile, worktree_path)
        "pipelines-#{profile}-#{File.basename(worktree_path)}"
      end

      # Everything one worktree owns: the box of every registered profile (and the
      # dev box even when unregistered) with its volumes, the clone, and both
      # registry rows. Images stay. A refused clone keeps its worktree row.
      def remove_identifier(database, identifier, worktree_path)
        profiles = database.execute('SELECT profile FROM sandbox_containers WHERE identifier = ?;', [ identifier ]).flatten
        (profiles | [ DEV_PROFILE ]).each { |profile| cleanup_container(container_name_for(profile, worktree_path)) } if worktree_path
        database.execute('DELETE FROM sandbox_containers WHERE identifier = ?;', [ identifier ])
        pushed = worktree_path && Worktree.classify(worktree_path) == :clone && branch_pushed?(database, identifier, worktree_path)
        kind = worktree_path ? cleanup_worktree(database, identifier, worktree_path) : :missing
        return kind if kind == :refuse

        Worktree.prune if kind == :legacy
        database.execute('DELETE FROM worktrees WHERE identifier = ?;', [ identifier ])
        puts "Removed sandbox worktree #{identifier}.#{' Its branch lives on GitHub.' if pushed}"
        kind
      end

      def branch_of(database, identifier)
        number = identifier.start_with?('GH-') ? Issue.number(identifier) : nil
        cached = number && database.get_first_value('SELECT branch FROM issues WHERE number = ? LIMIT 1;', [ number ])
        cached || "chore/#{identifier}"
      end

      def read_ref(clone, ref)
        git_dir = File.join(clone, '.git')
        loose = File.join(git_dir, ref)
        return File.read(loose).strip if File.file?(loose) && !File.symlink?(loose)

        packed = File.join(git_dir, 'packed-refs')
        return unless File.file?(packed) && !File.symlink?(packed)

        File.foreach(packed) do |line|
          sha, name = line.chomp.split(' ', 2)
          return sha if name == ref
        end
        nil
      end
    end

    class CleanupFinished < Dry::CLI::Command
      include CleanupSupport

      FINISHED_CONTAINERS = <<~SQL
        SELECT sandbox_containers.identifier, sandbox_containers.profile, worktrees.worktree_path
        FROM sandbox_containers
        JOIN worktrees ON worktrees.identifier = sandbox_containers.identifier
        WHERE sandbox_containers.status = 'finished'
        ORDER BY sandbox_containers.updated_at, sandbox_containers.rowid;
      SQL

      ACTIVE_TICKETS = <<~SQL
        SELECT sandbox_containers.identifier, sandbox_containers.profile, worktrees.ticket
        FROM sandbox_containers
        JOIN worktrees ON worktrees.identifier = sandbox_containers.identifier
        WHERE sandbox_containers.status = 'active' AND worktrees.ticket IS NOT NULL
        ORDER BY sandbox_containers.updated_at, sandbox_containers.rowid;
      SQL


      desc 'Remove containers, volumes and worktrees whose lifecycle status is finished, then unused agent images'

      def call(**)
        database = Database.open
        mark_closed_issues_finished(database)
        records = database.execute(FINISHED_CONTAINERS)
        if records.empty?
          puts 'No finished sandbox containers.'
        else
          cleanup_records(database, records)
        end
        remove_unused_agent_images
      ensure
        database&.close
      end

      private

      def cleanup_records(database, records)
        touched_identifiers = records.map do |identifier, profile, worktree_path|
          cleanup_container_record(database, identifier, profile, worktree_path)
        end
        removed_legacy = touched_identifiers.uniq.map { |identifier| cleanup_worktree_record(database, identifier) }
        Worktree.prune if removed_legacy.include?(:legacy)
      end

      def cleanup_container_record(database, identifier, profile, worktree_path)
        cleanup_container(container_name_for(profile, worktree_path))
        database.execute(
          'DELETE FROM sandbox_containers WHERE identifier = ? AND profile = ?;',
          [ identifier, profile ]
        )
        puts "Cleaned up #{identifier} (#{profile})."
        identifier
      end

      def cleanup_worktree_record(database, identifier)
        remaining = database.get_first_value(
          'SELECT COUNT(*) FROM sandbox_containers WHERE identifier = ?;',
          [ identifier ]
        )
        return unless remaining.zero?

        worktree_path = database.get_first_value('SELECT worktree_path FROM worktrees WHERE identifier = ?;', [ identifier ])
        pushed = worktree_path && Worktree.classify(worktree_path) == :clone && branch_pushed?(database, identifier, worktree_path)
        kind = worktree_path ? cleanup_worktree(database, identifier, worktree_path) : :missing
        return kind if kind == :refuse

        database.execute('DELETE FROM worktrees WHERE identifier = ?;', [ identifier ])
        puts "Removed sandbox worktree for #{identifier}.#{' Its branch lives on GitHub.' if pushed}"
        kind
      end

      def mark_closed_issues_finished(database)
        active_tickets = database.execute(ACTIVE_TICKETS)
        return if active_tickets.empty?

        closed_tickets = active_tickets.map(&:last).uniq.select do |ticket|
          refresh_issue_state(database, ticket) == 'CLOSED'
        end

        active_tickets.each do |identifier, profile, ticket|
          mark_finished(database, identifier, profile) if closed_tickets.include?(ticket)
        end
      end

      def mark_finished(database, identifier, profile)
        database.execute(
          "UPDATE sandbox_containers SET status = 'finished', updated_at = CURRENT_TIMESTAMP " \
            'WHERE identifier = ? AND profile = ?;',
          [ identifier, profile ]
        )
        puts "Marked #{identifier} (#{profile}) finished because its GitHub issue is closed."
      end

      def refresh_issue_state(database, ticket)
        number = Issue.number(ticket)
        state = Issue.fetch(number).fetch('state')
        database.execute(
          'UPDATE issues SET state = ?, updated_at = CURRENT_TIMESTAMP WHERE number = ?;',
          [ state, number ]
        )
        state
      end
    end

    # wt-remove: one worktree and everything it owns; images stay.
    class RemoveWorktree < Dry::CLI::Command
      include CleanupSupport

      desc 'Remove one worktree: its boxes (every profile), their volumes, the clone and its registry rows'

      argument :identifier, required: true, desc: 'An issue (GH-<number>, number or URL), scratch name, clone folder or box name'
      option :force, type: :boolean, default: false, desc: 'Remove even when its branch has unpushed commits'
      option :keep_sessions, type: :boolean, default: false,
                             desc: 'First save every agent session transcript of its boxes on the host'

      def call(identifier:, force: false, keep_sessions: false, **)
        database = Database.open
        identifier = WorktreeName.resolve(database, identifier)
        worktree_path = database.get_first_value('SELECT worktree_path FROM worktrees WHERE identifier = ?;', [ identifier ])
        boxes = database.get_first_value('SELECT COUNT(*) FROM sandbox_containers WHERE identifier = ?;', [ identifier ])
        raise Error, "No sandbox worktree is registered for #{identifier}." if worktree_path.nil? && boxes.zero?

        refuse_unpushed(database, identifier, worktree_path) unless force
        save_sessions(database, identifier, worktree_path) if keep_sessions && worktree_path
        raise Error, "Could not remove #{worktree_path}; see above." if remove_identifier(database, identifier, worktree_path) == :refuse
      ensure
        database&.close
      end

      private

      # Every box first, so a box that cannot be read stops the removal before anything is gone.
      def save_sessions(database, identifier, worktree_path)
        profiles = database.execute('SELECT profile FROM sandbox_containers WHERE identifier = ?;', [ identifier ]).flatten
        boxes = (profiles | [ DEV_PROFILE ]).map { |profile| container_name_for(profile, worktree_path) }
        volumes = podman_lines('volume', 'ls', '--format', '{{.Name}}')
        present = boxes.select { |box| system('podman', 'container', 'exists', box) }
        (boxes - present).each do |box|
          next unless volumes.include?("#{box}-home")

          raise Error, "#{box} is gone, so its home volume #{box}-home cannot be read and its agent sessions " \
                       "cannot be saved. Run wt-remove without --keep-sessions to drop them."
        end

        destination = File.join(Sessions.root, identifier, Time.now.utc.strftime('%Y%m%dT%H%M%S%LZ'))
        present.each do |box|
          count = Sessions.save(box, File.join(destination, box))
          if count.zero?
            puts "No agent sessions in #{box}."
          else
            puts "Saved #{count} agent session #{count == 1 ? 'file' : 'files'} from #{box} to #{File.join(destination, box)}"
          end
        end
      end

      def refuse_unpushed(database, identifier, worktree_path)
        return unless worktree_path && Worktree.classify(worktree_path) == :clone

        branch = unpushed_branch(database, identifier, worktree_path) or return
        raise Error, "#{identifier} has unpushed commits on #{branch}; push them, or remove it anyway with --force."
      end
    end

    # wt-cleanup: stale worktrees (closed or merged issue, marked finished, clone
    # gone, stopped scratch box) and orphaned boxes and volumes, of every profile.
    # Lists them, asks, removes, then drops agent images no container uses.
    class CleanupStale < Dry::CLI::Command
      include CleanupSupport

      EGRESS_LABEL = 'io.pipelines.sandbox.egress=gateway'
      WORKTREES = 'SELECT identifier, worktree_path, ticket FROM worktrees ORDER BY identifier;'

      desc 'Remove stale worktrees and orphaned boxes and volumes (asks first), then unused agent images'

      option :dry_run, type: :boolean, default: false, desc: 'Only list what is stale'
      option :yes, type: :boolean, default: false, desc: 'Do not ask before removing'

      def call(dry_run: false, yes: false, **)
        database = Database.open
        stale = stale_worktrees(database)
        boxes = orphan_boxes(database)
        volumes = orphan_volumes(database, boxes)

        if stale.empty? && boxes.empty? && volumes.empty?
          puts 'Nothing stale.'
          remove_unused_agent_images if yes
          return
        end

        print_plan(database, stale, boxes, volumes)
        return if dry_run
        return puts('Nothing removed.') unless yes || confirmed?

        stale.each { |identifier, worktree_path, _| remove_identifier(database, identifier, worktree_path) }
        boxes.each { cleanup_container(_1) }
        volumes.each { remove_volume(_1) }
        remove_unused_agent_images
      ensure
        database&.close
      end

      private

      # [identifier, worktree_path, reasons] for each stale registered worktree.
      def stale_worktrees(database)
        database.execute(WORKTREES).filter_map do |identifier, worktree_path, ticket|
          reasons = stale_reasons(database, identifier, worktree_path, ticket)
          [ identifier, worktree_path, reasons ] unless reasons.empty?
        end
      end

      def stale_reasons(database, identifier, worktree_path, ticket)
        reasons = []
        reasons << 'marked finished' if profile_statuses(database, identifier).value?('finished')
        reasons << 'its clone is gone' if Worktree.classify(worktree_path) == :missing
        reasons << issue_reason(ticket) if ticket
        reasons << scratch_reason(database, identifier, worktree_path) if identifier.start_with?('scratch-')
        reasons.compact
      end

      def profile_statuses(database, identifier)
        database.execute('SELECT profile, status FROM sandbox_containers WHERE identifier = ?;', [ identifier ]).to_h
      end

      def issue_reason(ticket)
        number = Issue.number(ticket)
        state = Issue.fetch(number).fetch('state')
        "issue ##{number} #{state.downcase}" if %w[CLOSED MERGED].include?(state)
      rescue Error => e
        warn "#{e.message}; keeping #{ticket}."
        nil
      end

      # A scratch worktree has no issue to close; it is stale once none of its boxes runs.
      def scratch_reason(database, identifier, worktree_path)
        states = box_names(database, identifier, worktree_path).filter_map { box_state(_1) }
        return 'no container' if states.empty?

        'box stopped' unless states.include?('running')
      end

      def box_names(database, identifier, worktree_path)
        (profile_statuses(database, identifier).keys | [ DEV_PROFILE ]).map { container_name_for(_1, worktree_path) }
      end

      def box_state(name)
        output, status = Open3.capture2('podman', 'container', 'inspect', '--format', '{{.State.Status}}', name, err: File::NULL)
        output.strip if status.success?
      end

      def registered_names(database)
        database.execute(WORKTREES).map { |_, worktree_path, _| File.basename(worktree_path) }
      end

      # A pipelines-* name belongs to a registered worktree when it ends in that clone's name;
      # a near miss keeps the box or volume, never removes it.
      def belongs_to_worktree?(name, worktree_names)
        worktree_names.any? { name.end_with?("-#{_1}") }
      end

      # Agent boxes (run-agent labels them) that no registered worktree owns; never the gateway.
      def orphan_boxes(database)
        worktree_names = registered_names(database)
        podman_lines('container', 'list', '--all', '--filter', "label=#{EGRESS_LABEL}", '--format', '{{.Names}}').select do |name|
          name.start_with?('pipelines-') && !name.start_with?('pipelines-sandbox-') && !belongs_to_worktree?(name, worktree_names)
        end
      end

      # Box volumes whose box is gone and that no registered worktree owns; an orphan box's
      # volumes go with the box.
      def orphan_volumes(database, boxes)
        worktree_names = registered_names(database)
        podman_lines('volume', 'ls', '--format', '{{.Name}}').select do |volume|
          owner = volume.sub(BOX_VOLUME_SUFFIX, '')
          owner != volume && owner.start_with?('pipelines-') && !owner.start_with?('pipelines-sandbox-') &&
            !boxes.include?(owner) && !belongs_to_worktree?(owner, worktree_names)
        end
      end

      def print_plan(database, stale, boxes, volumes)
        unless stale.empty?
          puts 'Stale sandbox worktrees:'
          stale.each { |identifier, worktree_path, reasons| puts "  #{identifier}: #{plan_details(database, identifier, worktree_path, reasons)}" }
        end
        puts "Orphaned boxes: #{boxes.join(', ')}" unless boxes.empty?
        puts "Orphaned volumes: #{volumes.join(', ')}" unless volumes.empty?
        puts 'Then agent images that no container uses are removed.'
      end

      def plan_details(database, identifier, worktree_path, reasons)
        details = reasons.dup
        box_names(database, identifier, worktree_path).each do |name|
          state = box_state(name)
          details << "#{name} #{state}" if state
        end
        case Worktree.classify(worktree_path)
        when :clone
          branch = unpushed_branch(database, identifier, worktree_path)
          details << "UNPUSHED commits on #{branch}" if branch
        when :refuse
          details << 'folder kept: not a sandbox clone or linked worktree, remove it by hand'
        end
        details.join('; ')
      end

      def confirmed?
        print 'Remove these? [y/N] '
        $stdout.flush
        $stdin.gets.to_s.strip.match?(/\Ay(?:es)?\z/i)
      end

      def remove_volume(volume)
        puts "Removing sandbox volume: #{volume}"
        raise Error, "Could not remove sandbox volume: #{volume}" unless system('podman', 'volume', 'rm', volume, out: File::NULL)
      end
    end

    register 'issue_to_branch', IssueToBranch
    register 'register_worktree', RegisterWorktree
    register 'get_worktree', GetWorktree
    register 'register_container', RegisterContainer
    register 'get_container_status', GetContainerStatus
    register 'update_container_status', UpdateContainerStatus
    register 'container_port', ContainerPort
    register 'cleanup_finished', CleanupFinished
    register 'remove_worktree', RemoveWorktree
    register 'cleanup_stale', CleanupStale
  end
end

begin
  Dry::CLI.new(DbHelper::Commands).call
rescue DbHelper::Error, JSON::ParserError, KeyError => e
  warn "Error: #{e.message}"
  exit 1
end
