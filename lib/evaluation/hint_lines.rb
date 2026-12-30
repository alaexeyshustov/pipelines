module Evaluation
  # The lines of a hints text area as an array: the text is cut to +limit+ characters first, then split on
  # newlines, trimmed and stripped of blank lines.
  module HintLines
    def self.call(text, limit:) = text.to_s[0, limit].to_s.split(/\r?\n/).map(&:strip).reject(&:empty?)
  end
end
