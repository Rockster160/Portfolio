require "net/http"

module ModelFiles
  # Opening a link that may be a model file, or a page with links to some.
  #
  # Every hop is checked the way Familiar::WebPage checks one, so a link can't be
  # used to reach a machine on the network. Anything that goes wrong is raised as a
  # sentence about the link, since a talent reads it out.
  module Download
    module_function

    OPEN_TIMEOUT = 8
    READ_TIMEOUT = 20
    DEADLINE = 45
    MAX_HOPS = 5
    MAX_PAGE_BYTES = 2.megabytes

    # Sites where a person has to press Download: they ask for a sign-in or a
    # check that somebody is there, which is not ours to get around.
    BY_HAND = {
      "printables.com"    => "Printables",
      "thingiverse.com"   => "Thingiverse",
      "makerworld.com"    => "MakerWorld",
      "thangs.com"        => "Thangs",
      "cults3d.com"       => "Cults",
      "myminifactory.com" => "MyMiniFactory",
      "crealitycloud.com" => "Creality Cloud",
    }.freeze

    # The person has to download it: `site` is whose page it is.
    class ByHand < StandardError
      attr_reader :site

      def initialize(site)
        @site = site
        super("#{site} only lets a person download that")
      end
    end

    # { name:, bytes: } for a file, or { links: [url, ...] } for a page.
    def call(url)
      uri = Familiar::WebPage.checked_uri(raw_github(url))
      Timeout.timeout(DEADLINE) {
        MAX_HOPS.times {
          site = by_hand(uri.host)
          raise ByHand, site if site

          found = get(uri)
          return found unless found[:location]

          uri = Familiar::WebPage.checked_uri(URI.join(uri, found[:location]).to_s)
        }
      }
      raise "#{uri.host} keeps redirecting, so there's no file to land on"
    rescue Timeout::Error, SystemCallError, SocketError, IOError, OpenSSL::SSL::SSLError
      raise "couldn't download that link"
    end

    def by_hand(host)
      name = host.to_s.downcase
      BY_HAND.detect { |domain, _| name == domain || name.end_with?(".#{domain}") }&.last
    end

    # A file's page on GitHub is a viewer; the file itself is a step away.
    def raw_github(url)
      url.to_s.strip.sub(%r{\A(https?://github\.com/[^/]+/[^/]+)/blob/}, '\1/raw/')
    end

    def get(uri)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = OPEN_TIMEOUT
      http.read_timeout = READ_TIMEOUT
      request = Net::HTTP::Get.new(uri, "User-Agent" => Familiar::WebPage::USER_AGENT)
      found = nil
      http.start { |open| open.request(request) { |response| found = read(uri, response) } }
      found
    end

    def read(uri, response)
      return { location: response["location"].to_s } if response.is_a?(Net::HTTPRedirection)
      # A refusal is the site asking for a person, whichever site it is.
      raise ByHand, uri.host if [401, 403].include?(response.code.to_i)
      raise "#{uri.host} answered #{response.code} for that link" unless response.is_a?(Net::HTTPSuccess)

      name = file_name(uri, response)
      return { name: name, bytes: body(response, MAX_BYTES) } if ModelFiles.accepts?(name)
      raise "that link isn't a model file" unless response.content_type.to_s.include?("html")

      { links: links(uri, body(response, MAX_PAGE_BYTES)) }
    end

    def file_name(uri, response)
      given = response["content-disposition"].to_s[/filename="?([^";]+)"?/i, 1]
      (given || URI::DEFAULT_PARSER.unescape(uri.path)).split("/").last.to_s.strip
    end

    def body(response, limit)
      bytes = String.new(encoding: Encoding::BINARY)
      response.read_body { |chunk|
        bytes << chunk
        raise "that file is too big (max #{limit / 1.megabyte}MB)" if bytes.bytesize > limit
      }
      bytes
    end

    def links(uri, html)
      found = ::Nokogiri::HTML(html).css("a[href]").filter_map { |link|
        target = join(uri, link["href"])
        target.to_s if target.is_a?(URI::HTTP) && ModelFiles.accepts?(target.path)
      }
      found.uniq
    end

    def join(uri, href)
      URI.join(uri, href.to_s.strip)
    rescue URI::Error
      nil
    end
  end
end
