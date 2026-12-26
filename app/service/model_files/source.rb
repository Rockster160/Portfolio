require "zip"

module ModelFiles
  # What there is to print behind a link or a file somebody sent: a list of parts,
  # each a name and a way to read it. A zip is every model inside it, and a page is
  # every model it links to.
  class Source
    Part = Struct.new(:name, :reader) {
      def bytes
        reader.call
      end
    }

    ALL = /\A\s*(all|everything|every ?one|all of (them|it))\s*\z/i
    MAX_PARTS = 40

    class << self
      def from_link(url)
        found = Download.call(url)
        return from_file(found[:name], found[:bytes]) if found[:bytes]
        raise Download::ByHand, URI(url.to_s.strip).host if found[:links].empty?

        new(found[:links].first(MAX_PARTS).map { |link| linked(link) })
      end

      def from_blobs(files)
        parts = files.flat_map { |file|
          name = file.filename.to_s
          next [Part.new(name, -> { file.download })] if ModelFiles.model?(name)

          from_file(name, file.download).parts
        }
        new(parts)
      end

      def from_file(name, bytes)
        return new([Part.new(name, -> { bytes })]) if ModelFiles.model?(name)

        new(unzip(bytes))
      end

      private

      # A linked zip is opened when it's picked, so only a zip with one model in
      # it can stand for a part.
      def linked(link)
        name = URI::DEFAULT_PARSER.unescape(URI(link).path).split("/").last
        Part.new(name, -> {
          found = Download.call(link)
          raise "#{name} didn't download as a file" if found[:bytes].nil?
          next found[:bytes] if ModelFiles.model?(name)

          inside = from_file(found[:name], found[:bytes]).parts
          raise "#{name} has #{inside.size} models in it, so send that zip here" unless inside.one?

          inside.first.bytes
        })
      end

      def unzip(bytes)
        entries = ::Zip::File.open_buffer(StringIO.new(bytes)).select { |entry|
          entry.file? && ModelFiles.model?(entry.name) && !entry.name.match?(%r{(\A|/)(__MACOSX/|\._)})
        }
        entries.first(MAX_PARTS).map { |entry|
          Part.new(::File.basename(entry.name), -> { unpack(entry) })
        }
      rescue ::Zip::Error
        raise "that zip wouldn't open"
      end

      # Read to the limit rather than to the size the zip claims for it.
      def unpack(entry)
        bytes = entry.get_input_stream { |io| io.read(MAX_BYTES + 1) }.to_s
        raise "#{entry.name} is too big to print" if bytes.bytesize > MAX_BYTES

        bytes
      end
    end

    attr_reader :parts

    def initialize(parts)
      @parts = parts
    end

    def names
      parts.map(&:name)
    end

    # The parts they asked for, by name: "lid, base", or "all". With nothing asked
    # for, the only one there is. Empty when it takes a question to know.
    def pick(wanted)
      return (parts.one? ? parts : []) if wanted.blank?
      return parts if wanted.match?(ALL)

      found = wanted.split(",").map { |want| matching(want) }
      found.any?(&:empty?) ? [] : found.flatten.uniq
    end

    private

    def matching(want)
      asked = folded(want.strip)
      return [] if asked.empty?

      spelled = parts.index_with { |part| folded(part.name) }
      exact = parts.select { |part| spelled[part] == asked }
      return exact.first(1) if exact.any?

      words = asked.split
      close = parts.select { |part| words.all? { |word| spelled[part].include?(word) } }
      close.one? ? close : []
    end

    def folded(name)
      stem = ModelFiles.model?(name) ? ::File.basename(name, ".*") : name
      ::Familiar::PrintHistory.folded(stem)
    end
  end
end
