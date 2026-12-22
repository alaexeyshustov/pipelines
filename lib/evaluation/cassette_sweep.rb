module Evaluation
  module CassetteSweep
    # Ignores the -<model> suffix so cassettes compare by <agent>/<64-hex content key>.
    KEY = /\A(?<prefix>.*?\/\h{64})/

    module_function

    def orphans(dir:, referenced:)
      library = dir.parent
      keys = referenced.to_set { |name| identity(name) }
      Dir.glob("**/*.yml", base: dir.to_s).sort.filter_map do |relative|
        path = dir.join(relative)
        path.to_s unless keys.include?(identity(path.relative_path_from(library).sub_ext("").to_s))
      end
    end

    def identity(name)
      name[KEY, :prefix] || name
    end
  end
end
