module Evaluation
  # Finds recorded VCR cassettes that no gate case references any more.
  module CassetteSweep
    KEY = /\A(?<prefix>.*?\/\h{64})/

    module_function

    # dir lies inside a cassette library (its parent); referenced holds library-relative names without .yml.
    # Names compare as <agent>/<64 hex content key>, so the -<model> suffix is ignored.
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
