module Emails
  module Adapters
    class ImapBodyStructure
      MAX_DEPTH = 10
      TEXT_TYPES = %w[text/plain text/html].freeze
      ENCODINGS = %w[7bit 8bit binary base64 quoted-printable].freeze

      Leaf = Data.define(:path, :mime_type, :charset, :encoding, :size, :filename, :inline, :location)

      class Leaf
        # Matches Mail#find_attachment: a named or located part is an attachment, not body text.
        def text?
          TEXT_TYPES.include?(mime_type) && filename.nil? && location.nil?
        end

        def attachment?
          !filename.nil? && !inline
        end

        def part_numbers
          path.split(".").map(&:to_i)
        end
      end

      def self.leaves(structure)
        new.leaves(structure)
      end

      def leaves(structure)
        return [] unless structure

        walk(structure, structure.multipart? ? [] : [ 1 ])
      end

      private

      # A multipart at MAX_DEPTH would put its children deeper, so its whole subtree is dropped with one warning.
      def walk(node, numbers)
        case node
        when Net::IMAP::BodyTypeMultipart
          if numbers.size >= MAX_DEPTH
            Rails.logger.warn("IMAP BODYSTRUCTURE nested deeper than #{MAX_DEPTH} levels; parts below #{numbers.join('.')} skipped")
            return []
          end

          node.parts.each_with_index.flat_map { |part, index| walk(part, numbers + [ index + 1 ]) }
        else
          [ leaf(node, numbers) ]
        end
      end

      def leaf(node, numbers)
        params = parameters(node.param)
        Leaf.new(
          path: numbers.join("."), mime_type: "#{node.media_type}/#{node.subtype}".downcase,
          charset: params["charset"], # : String?
          encoding: encoding(node.encoding), size: node.size, filename: filename(node, params),
          inline: inline?(node), location: node.location
        )
      end

      def inline?(node)
        node.disposition&.dsp_type.to_s.casecmp?("inline")
      end

      def encoding(value)
        name = value.to_s.downcase
        ENCODINGS.include?(name) ? name : "7bit"
      end

      def filename(node, type_params)
        name = parameters(node.disposition&.param)["filename"] || type_params["name"] # : String?
        name && Mail::Encodings.value_decode(name) # : String
      end

      # net-imap upcases parameter keys; Mail::ParameterHash joins and decodes RFC 2231 continuations.
      def parameters(params)
        hash = Mail::ParameterHash.new
        params&.each { |key, value| hash[key.downcase] = value }
        hash
      end
    end
  end
end
