# image_processing 2.x (security upgrade from 1.14) changed one default the
# app relies on: libvips resizes (resize_to_limit / resize_to_fill, i.e. every
# Active Storage variant in AttachmentHelper) are no longer sharpened unless
# `sharpen:` is passed. 1.x always applied SHARPEN_MASK, which 2.x still ships
# and applies for `sharpen: true`.
#
# Restoring the 1.x default here — instead of adding `sharpen: true` to every
# variant — keeps the generated images identical to 1.x AND keeps every
# variant's variation key (a digest of the transformations) unchanged, so no
# stored variant is regenerated or orphaned. An explicit `sharpen:` (false, or
# a custom mask) still wins.
#
# The override stays PRIVATE, like the method it wraps: a public method on the
# processor would become a callable image operation (the very surface the
# 2.0.3 / 2.2.1 advisories closed). Pinned by
# spec/initializers/image_processing_spec.rb.
#
# Where libvips itself is not installed (a tooling-only machine, such as CI's
# scan_js job running bin/importmap), the binding cannot load and no image can
# be processed at all, so there is nothing to patch: boot continues with a
# warning instead of failing. Every place that processes images (Dockerfile,
# CI test jobs, development) installs libvips.
module ImageProcessingVipsSharpenDefault
  private

  def thumbnail(width, height, sharpen: true, **options)
    super
  end
end

begin
  require "image_processing/vips"
  ImageProcessing::Vips::Processor.prepend(ImageProcessingVipsSharpenDefault)
rescue LoadError => e
  Rails.logger.warn("[image_processing] image processing unavailable (#{e.message.lines.first&.strip}); " \
                    "default resize sharpening not installed — no image can be processed in this process")
end
