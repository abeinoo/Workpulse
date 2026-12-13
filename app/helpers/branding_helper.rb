# frozen_string_literal: true

# Single source for Work Pulse app-icon URLs in views.
#
# The icon files live in public/ (browsers and PWA installers request them at
# fixed root paths) and production serves public/ with a one-year
# cache-control header. Every reference therefore carries ?v=ASSET_VERSION.
# When the icons are regenerated (script/branding/generate_icons.rb), bump
# ASSET_VERSION here and the same `?v=` in the static files that cannot call
# this helper: public/manifest.json, app/views/pwa/manifest.json.erb,
# public/offline.html and public/service-worker.js (also bump its
# CACHE_VERSION).
module BrandingHelper
  ASSET_VERSION = "2"

  BRAND_ICONS = {
    svg: "icon.svg",
    png_192: "icon-192.png",
    png_512: "icon.png",
    favicon_16: "favicon-16x16.png",
    favicon_32: "favicon-32x32.png",
    favicon_ico: "favicon.ico",
    apple_touch: "apple-touch-icon.png"
  }.freeze

  def brand_icon_path(variant = :svg)
    "/#{BRAND_ICONS.fetch(variant)}?v=#{ASSET_VERSION}"
  end

  # The two-tone wordmark ("Work Pulse" / "نبض العمل"). Word order comes from
  # the locale (brand.wordmark_html); the classes carry the colours, so
  # "work" stays navy and "pulse" silver in every language.
  # Photograph for the sign-in visual panel. None is licensed yet: until one is
  # added at this path the panel shows the brand composition alone (gradient,
  # pulse line and the WP mark).
  AUTH_VISUAL_IMAGE = "auth/sign-in-visual.jpg"

  def auth_visual_image_url
    return @auth_visual_image_url if defined?(@auth_visual_image_url)

    @auth_visual_image_url = (asset_path(AUTH_VISUAL_IMAGE) if Rails.root.join("app/assets/images", AUTH_VISUAL_IMAGE).exist?)
  end

  def brand_wordmark(work_class:, pulse_class:)
    t("brand.wordmark_html",
      work: tag.span(t("brand.work"), class: work_class),
      pulse: tag.span(t("brand.pulse"), class: pulse_class))
  end
end
