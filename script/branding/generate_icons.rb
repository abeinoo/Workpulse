# frozen_string_literal: true

# Generates every Work Pulse icon asset in public/ from one vector definition
# of the "WP" monogram, so all sizes share the same geometry and colours.
#
#   ruby script/branding/generate_icons.rb
#
# Requires rsvg-convert (librsvg) and ImageMagick (`magick`) on the PATH.
# After regenerating, bump BrandingHelper::ASSET_VERSION and the `?v=`
# query strings listed in that helper's comment: public/ is served with a
# one-year cache-control header, so unchanged URLs keep the old icon.
#
# Geometry was measured from the approved reference artwork
# (workpulse_wp_icon_reference.png, 800 x 800, tile spanning x/y 7..793).
# Every coordinate below is in that reference's pixel space; `place` maps it
# onto the 1024 canvas. The monogram is one closed outline: a "\ Λ /" W whose
# last stroke runs into the P's top bar, and a P whose counter opens through
# a thin slit to the baseline, leaving a narrow separate stem.

require "fileutils"

PUBLIC = File.expand_path("../../public", __dir__)

def num(n) = format("%.1f", n).sub(/\.0\z/, "")

# ── Monogram outline (reference pixel space) ─────────────────────────────────
K      = 0.355   # stroke slant: horizontal run per unit of height
TOP    = 258.0
BASE   = 569.0
ROUND  = 11.0    # corner rounding radius

# Slanted edge lines: "\" runs right as y grows, "/" runs left.
BACK = ->(x0, y0) { ->(y) { x0 + K * (y - y0) } }
FWD  = ->(x0, y0) { ->(y) { x0 - K * (y - y0) } }

L1  = BACK.(89.5, TOP)   # W left arm, outer
L2  = BACK.(170.5, TOP)  # W left arm, inner
L3  = FWD.(298.8, TOP)   # middle peak, left outer
L4  = FWD.(316.0, 435)   # middle peak, left inner (notch)
L5  = BACK.(334.0, 435)  # middle peak, right inner (notch)
L6  = BACK.(352.2, TOP)  # middle peak, right outer
L7  = FWD.(419.0, 435)   # W right arm, outer
L8  = FWD.(503.0, 435)   # W right arm, inner = counter / slit left wall
L9  = FWD.(536.0, 435)   # P stem, left = slit right wall
L10 = FWD.(588.3, 435)   # P stem, right

# Point where two slanted lines meet (bisection; both are linear in y).
def cross(a, b, lo = 0.0, hi = 800.0)
  40.times do
    mid = (lo + hi) / 2
    (a.(lo) - b.(lo)) * (a.(mid) - b.(mid)) <= 0 ? hi = mid : lo = mid
  end
  y = (lo + hi) / 2
  [ a.(y), y ]
end

def arc(cx, cy, r, from_deg, to_deg, step: 1.5)
  n = [ ((to_deg - from_deg).abs / step).ceil, 1 ].max
  (0..n).map do |i|
    t = (from_deg + (to_deg - from_deg) * i.fdiv(n)) * Math::PI / 180
    [ cx + r * Math.cos(t), cy + r * Math.sin(t) ]
  end
end

BOWL_RIGHT = 731.0
BOWL_BASE  = 485.0
CTR_TOP    = 330.0
CTR_BASE   = 412.0
CTR_RIGHT  = 648.0

# Clockwise in screen space (y down).
OUTLINE = [
  [ L1.(TOP), TOP ], [ L2.(TOP), TOP ],
  cross(L2, L3),                                         # left V, inner vertex
  [ L3.(TOP), TOP ], [ L6.(TOP), TOP ],
  cross(L6, L7),                                         # right V, inner vertex
  [ L7.(TOP), TOP ],
  *arc(BOWL_RIGHT - 90, TOP + 90, 90, -90, 0),           # bowl, top-right
  *arc(BOWL_RIGHT - 120, BOWL_BASE - 120, 120, 0, 90),   # bowl, bottom-right
  [ L10.(BOWL_BASE), BOWL_BASE ],                        # bowl meets stem
  [ L10.(BASE), BASE ], [ L9.(BASE), BASE ],             # stem foot
  [ L9.(CTR_BASE), CTR_BASE ],                           # slit up into counter
  *arc(CTR_RIGHT - 45, CTR_BASE - 45, 45, 90, 0),        # counter, bottom-right
  *arc(CTR_RIGHT - 25, CTR_TOP + 25, 25, 0, -90),        # counter, top-right
  [ L8.(CTR_TOP), CTR_TOP ],
  [ L8.(BASE), BASE ], [ L5.(BASE), BASE ],              # right V foot
  cross(L4, L5),                                         # middle notch apex
  [ L4.(BASE), BASE ], [ L1.(BASE), BASE ]               # left V foot
].freeze

# Moves every edge of a simple polygon inwards by d (vertex = intersection of
# the two shifted neighbouring edges). Stroking the result with a round join
# of width 2d restores the original outline with corners rounded by d.
def inset(points, d)
  pts = points.each_with_object([]) do |p, acc|
    acc << p unless acc.last && (acc.last[0] - p[0]).abs + (acc.last[1] - p[1]).abs < 1e-6
  end
  n = pts.size
  area = (0...n).sum { |i| a = pts[i]; b = pts[(i + 1) % n]; a[0] * b[1] - b[0] * a[1] }
  sign = area.positive? ? 1 : -1
  (0...n).map do |i|
    prev, cur, nxt = pts[i - 1], pts[i], pts[(i + 1) % n]
    (x1, y1, dx1, dy1), (x2, y2, dx2, dy2) = [ [ prev, cur ], [ cur, nxt ] ].map do |a, b|
      dx = b[0] - a[0]
      dy = b[1] - a[1]
      len = Math.hypot(dx, dy)
      [ a[0] - dy / len * sign * d, a[1] + dx / len * sign * d, dx, dy ]
    end
    den = dx1 * dy2 - dy1 * dx2
    next [ x1 + dx1, y1 + dy1 ] if den.abs < 1e-9

    t = ((x2 - x1) * dy2 - (y2 - y1) * dx2) / den
    [ x1 + t * dx1, y1 + t * dy1 ]
  end
end

GLYPH = inset(OUTLINE, ROUND).freeze
BBOX  = [ OUTLINE.map(&:first).minmax, OUTLINE.map(&:last).minmax ].freeze

# Maps reference space onto the 1024 canvas. fit 1.0 reproduces the reference
# proportions (monogram ≈ 81 % of the tile width), centred.
REF_TILE = 786.0
def place(fit)
  s = 1024 / REF_TILE * fit
  (x0, x1), (y0, y1) = BBOX
  cx = (x0 + x1) / 2
  cy = (y0 + y1) / 2
  [ s, ->(x, y) { [ 512 + (x - cx) * s, 512 + (y - cy) * s ] } ]
end

def glyph_path(fit)
  _, map = place(fit)
  "M" + GLYPH.map { |x, y| map.(x, y).map { |v| num(v) }.join(",") }.join(" L") + " Z"
end

# ── Tile: continuous-corner squircle, |x|^n + |y|^n = 1 ──────────────────────
SQUIRCLE_N = 4.25
def squircle(inset_px = 0, steps: 720)
  a = 512.0 - inset_px
  pts = (0...steps).map do |i|
    t = 2 * Math::PI * i / steps
    c = Math.cos(t)
    s = Math.sin(t)
    [ 512 + a * c.abs**(2 / SQUIRCLE_N) * (c <=> 0), 512 + a * s.abs**(2 / SQUIRCLE_N) * (s <=> 0) ]
  end
  "M" + pts.map { |x, y| "#{num(x)},#{num(y)}" }.join(" L") + " Z"
end

RIM = 10 # metallic rim width on the 1024 canvas

def defs(id, fit:, effects: true)
  s, map = place(fit)
  gy0 = map.(0, BBOX[1][0])[1]
  gy1 = map.(0, BBOX[1][1])[1]
  fx = if effects
    <<~SVG
      <filter id="#{id}-fx" x="-15%" y="-25%" width="130%" height="160%" color-interpolation-filters="sRGB">
        <feGaussianBlur in="SourceAlpha" stdDeviation="#{num(4 * s)}" result="soft"/>
        <feOffset in="soft" dy="#{num(-5 * s)}" result="up"/>
        <feComposite in="SourceAlpha" in2="up" operator="out" result="lower"/>
        <feFlood flood-color="#6E7889" flood-opacity="0.55"/>
        <feComposite in2="lower" operator="in" result="shade"/>
        <feOffset in="soft" dy="#{num(4 * s)}" result="down"/>
        <feComposite in="SourceAlpha" in2="down" operator="out" result="upper"/>
        <feFlood flood-color="#FFFFFF" flood-opacity="0.9"/>
        <feComposite in2="upper" operator="in" result="gloss"/>
        <feGaussianBlur in="SourceAlpha" stdDeviation="#{num(9 * s)}" result="sblur"/>
        <feOffset in="sblur" dy="#{num(9 * s)}" result="soff"/>
        <feFlood flood-color="#000000" flood-opacity="0.7"/>
        <feComposite in2="soff" operator="in" result="shadow"/>
        <feMerge>
          <feMergeNode in="shadow"/><feMergeNode in="SourceGraphic"/>
          <feMergeNode in="shade"/><feMergeNode in="gloss"/>
        </feMerge>
      </filter>
      <filter id="#{id}-glow" x="-5%" y="-5%" width="110%" height="110%">
        <feGaussianBlur stdDeviation="7"/>
      </filter>
      <clipPath id="#{id}-inner"><path d="#{squircle(RIM)}"/></clipPath>
    SVG
  end
  <<~SVG
    <defs>
      <linearGradient id="#{id}-rim" x1="0.25" y1="0" x2="0.75" y2="1">
        <stop offset="0" stop-color="#B4C6DE"/>
        <stop offset="0.35" stop-color="#6B83A6"/>
        <stop offset="0.7" stop-color="#2A3D5A"/>
        <stop offset="0.92" stop-color="#3A5274"/>
        <stop offset="1" stop-color="#5F7699"/>
      </linearGradient>
      <radialGradient id="#{id}-bg" cx="0.5" cy="0.32" r="0.8">
        <stop offset="0" stop-color="#03112A"/>
        <stop offset="0.55" stop-color="#010B1D"/>
        <stop offset="1" stop-color="#000818"/>
      </radialGradient>
      <linearGradient id="#{id}-glyph" x1="0" y1="#{num(gy0)}" x2="0" y2="#{num(gy1)}" gradientUnits="userSpaceOnUse">
        <stop offset="0" stop-color="#FBFBFC"/>
        <stop offset="0.45" stop-color="#EEF0F4"/>
        <stop offset="0.8" stop-color="#DCE0E6"/>
        <stop offset="1" stop-color="#BEC4CE"/>
      </linearGradient>
    #{fx}</defs>
  SVG
end

def monogram(id, fit:, effects: true)
  s, = place(fit)
  filter = effects ? %( filter="url(##{id}-fx)") : ""
  %(<path d="#{glyph_path(fit)}" fill="url(##{id}-glyph)" stroke="url(##{id}-glyph)" ) +
    %(stroke-width="#{num(2 * ROUND * s)}" stroke-linejoin="round"#{filter}/>\n)
end

def svg(body, width: 1024, height: 1024)
  <<~SVG.gsub(/^\s*\n/, "")
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{width} #{height}" width="#{width}" height="#{height}">
    <title>Work Pulse</title>
    #{body}
    </svg>
  SVG
end

# Primary app icon: squircle tile, transparent outside, metallic rim with a
# soft inner glow, monogram at the reference proportions.
def tile(id)
  defs(id, fit: 1.0) + <<~SVG + monogram(id, fit: 1.0)
    <path d="#{squircle}" fill="url(##{id}-rim)"/>
    <path d="#{squircle(RIM)}" fill="url(##{id}-bg)"/>
    <path d="#{squircle(RIM)}" fill="none" stroke="url(##{id}-rim)" stroke-width="22" stroke-opacity="0.55" clip-path="url(##{id}-inner)" filter="url(##{id}-glow)"/>
  SVG
end

icon = svg(tile("wp"))

# Full-bleed icon for Android maskable: opaque square, no rim, monogram inside
# the 80 % safe circle (half-diagonal at fit 0.84 is 38 % of the canvas).
full_bleed = svg(defs("wpm", fit: 0.84) + <<~SVG + monogram("wpm", fit: 0.84))
  <rect width="1024" height="1024" fill="url(#wpm-bg)"/>
SVG

# iOS touch icon: opaque square; iOS masks it to its own squircle, so the
# monogram keeps the reference size.
touch = svg(defs("wpt", fit: 1.0) + <<~SVG + monogram("wpt", fit: 1.0))
  <rect width="1024" height="1024" fill="url(#wpt-bg)"/>
SVG

# Favicon (16/32/48 px only): no rim or effects, slightly larger monogram so
# the letters stay legible at a few pixels.
small = svg(defs("wps", fit: 1.08, effects: false) + <<~SVG + monogram("wps", fit: 1.08, effects: false))
  <path d="#{squircle}" fill="url(#wps-bg)"/>
SVG

# Lockups (icon + "Work Pulse" wordmark) for documents and anywhere the full
# identity is needed. Colours match the in-app wordmark tokens.
def lockup(id, work_color, pulse_color)
  svg(<<~SVG, width: 1500, height: 400)
    <svg x="0" y="0" width="400" height="400" viewBox="0 0 1024 1024">
    #{tile(id)}
    </svg>
    <text x="460" y="262" font-family="-apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif" font-weight="800" font-size="190" letter-spacing="-4"><tspan fill="#{work_color}">Work</tspan> <tspan fill="#{pulse_color}">Pulse</tspan></text>
  SVG
end

sources = {
  "icon.svg" => icon,
  "icon-maskable.svg" => full_bleed,
  "logo-dark.svg" => lockup("wpd", "#F5F7FA", "#AFC1D9"),  # for dark backgrounds
  "logo-light.svg" => lockup("wpl", "#0B1A33", "#5B6F8E")  # for light backgrounds
}
sources.each { |name, content| File.write(File.join(PUBLIC, name), content) }

tmp_small = File.join(PUBLIC, ".icon-small.svg")
tmp_touch = File.join(PUBLIC, ".icon-touch.svg")
tmp_48 = File.join(PUBLIC, ".favicon-48.png")
File.write(tmp_small, small)
File.write(tmp_touch, touch)

def render(src, size, dest)
  system("rsvg-convert", "-w", size.to_s, "-h", size.to_s, src, "-o", dest, exception: true)
end

begin
  icon_svg = File.join(PUBLIC, "icon.svg")
  full_svg = File.join(PUBLIC, "icon-maskable.svg")
  touch_png = File.join(PUBLIC, "apple-touch-icon.png")

  render(tmp_small, 16, File.join(PUBLIC, "favicon-16x16.png"))
  render(tmp_small, 32, File.join(PUBLIC, "favicon-32x32.png"))
  render(tmp_small, 48, tmp_48)
  render(icon_svg, 192, File.join(PUBLIC, "icon-192.png"))
  render(icon_svg, 512, File.join(PUBLIC, "icon.png"))
  render(full_svg, 192, File.join(PUBLIC, "icon-maskable-192.png"))
  render(full_svg, 512, File.join(PUBLIC, "icon-maskable-512.png"))
  render(tmp_touch, 180, touch_png)

  system("magick", File.join(PUBLIC, "favicon-16x16.png"), File.join(PUBLIC, "favicon-32x32.png"),
         tmp_48, File.join(PUBLIC, "favicon.ico"), exception: true)
  # iOS ignores alpha on touch icons; flatten so no edge pixel is transparent.
  system("magick", touch_png, "-background", "#000818", "-alpha", "remove", "-alpha", "off",
         "-strip", "-define", "png:exclude-chunks=date,time", touch_png, exception: true)
ensure
  FileUtils.rm_f([ tmp_small, tmp_touch, tmp_48 ])
end

puts "Generated #{sources.size} SVG sources, 7 PNGs and favicon.ico in public/"
