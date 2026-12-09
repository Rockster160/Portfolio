# A hot link's icon as an image of its own, for the watch and a page's <img>,
# which fetch it with no sign-in. Each address changes whenever what it draws
# does, so it's kept for good.
class HotLinkIconsController < ApplicationController
  DATA_URL = %r{\Adata:(image/[\w.+-]+);base64,(.+)\z}m

  # A household upload, by a signed address since its id is just a number. An
  # SVG comes as a PNG to the watch, which can't draw one.
  def show
    icon = HouseholdIcon.find_signed(params[:id], purpose: AppDevices::HotLinkIcons::SIGNED_FOR)
    type, encoded = icon&.image_data.to_s.match(DATA_URL)&.captures
    return head(:not_found) if encoded.nil?

    bytes = Base64.decode64(encoded)
    if params[:format].to_s == "png" && type == "image/svg+xml"
      size = AppDevices::HotLinkIcons::PNG_SIZE
      bytes = SvgRaster.png(bytes, width: size, height: size)
      type = "image/png"
      return head(:not_found) if bytes.nil?
    end
    send_icon(bytes, type)
  end

  # A site icon drawn from the site's own icon font: an SVG for a page, a PNG
  # for the watch.
  def site
    name = params[:name].to_s
    bytes = params[:format].to_s == "png" ? SiteIconSvg.png(name) : SiteIconSvg.svg(name)
    return head(:not_found) if bytes.nil?

    send_icon(bytes, params[:format].to_s == "png" ? "image/png" : "image/svg+xml")
  end

  private

  def send_icon(bytes, type)
    expires_in 1.year, public: true
    # An SVG opened on its own would otherwise run any script inside it here.
    response.headers["Content-Security-Policy"] = "default-src 'none'; style-src 'unsafe-inline'; sandbox"
    send_data bytes, type: type, disposition: :inline
  end
end
