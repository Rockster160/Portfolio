module AppDevices
  # A hot link's icon, as each place draws it. A symbol draws everywhere. An
  # emoji, a site icon, an upload, an image or an SVG draws everywhere but the
  # app icon's long-press menu, which iOS limits to symbols, so a link there
  # shows the symbol picked in that list instead.
  class HotLinkIcons
    # An image pasted in place of an upload is kept on the link itself, so it
    # stays small enough to send to every phone.
    MAX_INLINE = 100_000
    UPLOAD_PREFIX = "hicon:".freeze
    SIGNED_FOR = :hot_link_icon
    # How big the watch and widgets get a picture drawn from an SVG.
    PNG_SIZE = 96

    # The icon as it's kept: blank as nil, refused when it's too big to keep.
    def self.clean!(ref, title)
      ref = ref.to_s.strip
      return if ref.blank?
      if ref.start_with?("data:", "<svg") && ref.bytesize > MAX_INLINE
        raise ArgumentError, "#{title}'s icon is too big to keep on it - upload it instead"
      end

      ref
    end

    def self.kind(ref)
      ref = ref.to_s.strip
      return :symbol if ref.blank? || HotLinks::SYMBOLS.key?(ref)
      return :site if ref.start_with?("ti-")
      return :svg if ref.start_with?("<svg", "data:image/svg")
      return :image if ref.start_with?(UPLOAD_PREFIX, "data:image/", "http://", "https://", "/")

      :emoji
    end

    # Whether the place draws the icon itself: everything but the app icon's
    # menu draws anything.
    def self.draws?(ref, place)
      place.to_sym != :phone_menu || kind(ref) == :symbol
    end

    def initialize(user)
      @user = user
      @uploads = {}
    end

    # The link as the place draws it: `icon` the symbol to show where only a
    # symbol draws, and `image` its own icon as the place draws it, when it
    # isn't a symbol. The menu's symbol is picked in its own list.
    def with_image(link, place, instead: nil)
      ref = link["icon"].to_s
      return link.merge("icon" => ref.presence || "bolt.fill").except("image") if self.class.kind(ref) == :symbol

      symbol = instead.to_h["icon"].presence || "bolt.fill"
      image = drawn(ref, place)
      shown = link.merge("icon" => symbol).except("image")
      image ? shown.merge("image" => image) : shown
    end

    # The icon by what the place can fetch or draw: an emoji as itself, a site
    # icon as itself on the phone (which has its font) and as a picture of it
    # elsewhere, an image by its address, and an SVG as one only where a
    # browser draws it. Nil for an upload since deleted.
    def drawn(ref, place)
      browser = place.to_sym == :page
      case self.class.kind(ref)
      when :emoji then ref
      when :site then site(ref, place)
      when :svg then browser ? svg_url(ref) : svg_png(ref)
      when :image then ref.start_with?(UPLOAD_PREFIX) ? upload_drawn(ref, browser) : ref
      end
    end

    private

    def routes = Rails.application.routes.url_helpers

    def site(ref, place)
      return unless SiteIconSvg.known?(ref)
      return ref if place.to_sym == :phone

      routes.hot_link_site_icon_path(ref, format: place.to_sym == :page ? :svg : :png)
    end

    def svg_url(ref)
      ref.start_with?("<svg") ? "data:image/svg+xml;base64,#{Base64.strict_encode64(ref)}" : ref
    end

    # A picture for places that can't draw an SVG, kept by what's in it.
    def svg_png(ref)
      markup = ref.start_with?("<svg") ? ref : Base64.decode64(ref.split(",", 2).last.to_s)
      png = SvgRaster.png(markup, width: PNG_SIZE, height: PNG_SIZE)
      "data:image/png;base64,#{Base64.strict_encode64(png)}" if png
    end

    # An upload is fetched from its own address, kept by the browser and the
    # watch, and changed whenever the upload is. An SVG upload comes as a
    # picture of it to anything but a browser.
    def upload_drawn(ref, browser)
      icon = upload(ref)
      return if icon.nil?

      svg = icon.image_data.start_with?("data:image/svg")
      routes.hot_link_icon_path(
        icon.signed_id(purpose: SIGNED_FOR),
        format: (:png if svg && !browser),
        v:      icon.updated_at.to_i,
      )
    end

    # Only an upload from their own household, since an id is just a number.
    def upload(ref)
      id = ref.delete_prefix(UPLOAD_PREFIX).to_i
      return @uploads[id] if @uploads.key?(id)

      @uploads[id] = @user.chore_household&.icons&.find_by(id: id)
    end
  end
end
