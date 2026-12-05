require "rails_helper"
require "vips"
require "open3"

# image_processing 1.14 -> 2.x security upgrade (GHSA-jm85-wxjw-3vv5,
# GHSA-v99p-m5vm-fqqc). Pins what the app depends on:
#   * the libvips processor is present (2.x made it a soft dependency) and is
#     Active Storage's variant processor;
#   * resizes are still sharpened by default, exactly as 1.x did
#     (config/initializers/image_processing.rb), so variants and their
#     variation keys are unchanged; an explicit `sharpen:` still wins;
#   * that override is not a callable image operation;
#   * libvips' untrusted loaders stay blocked, while every accepted upload
#     format still loads;
#   * every variant the app defines processes through Active Storage for
#     every raster format it accepts, and the analyzer reads dimensions.
# Images are generated here with libvips — no binary fixtures.
RSpec.describe "image_processing 2.x" do
  let(:dir) { Pathname(Dir.mktmpdir("image-processing-spec")) }

  after { FileUtils.remove_entry(dir) }

  def write_image(name, width: 640, height: 480, alpha: false)
    image = Vips::Image.gaussnoise(width, height, sigma: 40).cast(:uchar)
    image = image.bandjoin([ image, image ]) # RGB
    image = image.bandjoin(255) if alpha
    path = dir.join(name).to_s
    image.write_to_file(path)
    path
  end

  def thumbnail_bytes(path, **options)
    destination = dir.join("out-#{SecureRandom.hex(4)}.webp").to_s
    ImageProcessing::Vips.source(path).resize_to_limit(120, 120, **options).convert("webp").saver(quality: 85)
                         .call(destination: destination)
    File.binread(destination)
  end

  it "runs on image_processing 2.2.2+ with the libvips processor" do
    expect(Gem.loaded_specs["image_processing"].version).to be >= Gem::Version.new("2.2.2")
    expect(Gem.loaded_specs["ruby-vips"]).to be_present
    expect(Rails.application.config.active_storage.variant_processor).to eq(:vips)
  end

  # CI's scan_js job boots the app (bin/importmap) on a runner without
  # libvips: the binding must load lazily, as with 1.x, and the initializer
  # must not fail boot. Simulated with an FFI shim in a separate process.
  it "boots on a machine without libvips (the binding loads lazily)" do
    shim = dir.join("no_libvips.rb")
    File.write(shim, <<~RUBY)
      require "ffi"
      module FFI::Library
        alias_method :__orig_ffi_lib, :ffi_lib
        def ffi_lib(*names)
          raise LoadError, "Could not open library 'libvips.so.42': simulated" if names.flatten.any? { _1.to_s.include?("vips") }
          __orig_ffi_lib(*names)
        end
      end
    RUBY
    env = { "RUBYOPT" => "-r#{shim}", "RAILS_ENV" => "test" }
    output, status = Open3.capture2e(env, Rails.root.join("bin/rails").to_s, "runner", "puts :booted", chdir: Rails.root.to_s)
    expect(status).to be_success, output
    expect(output).to include("booted")
  end

  describe "default sharpening (1.x behaviour restored)" do
    let(:source) { write_image("photo.jpg") }

    it "sharpens by default, exactly like an explicit sharpen: true (1.x SHARPEN_MASK)" do
      expect(thumbnail_bytes(source)).to eq(thumbnail_bytes(source, sharpen: true))
    end

    it "lets an explicit sharpen: false turn it off" do
      expect(thumbnail_bytes(source, sharpen: false)).not_to eq(thumbnail_bytes(source))
    end

    it "keeps the override private — it is not a callable image operation" do
      processor = ImageProcessing::Vips::Processor
      expect(processor.private_method_defined?(:thumbnail)).to be(true)
      expect(processor.public_method_defined?(:thumbnail)).to be(false)
      expect(processor.ancestors.first).to eq(ImageProcessingVipsSharpenDefault)

      # Naming `thumbnail` as an operation reaches libvips' own `thumbnail`
      # operation (which rejects these arguments) — never the private override.
      expect(ImageProcessingVipsSharpenDefault.private_instance_methods(false)).to eq([ :thumbnail ])
      override_calls = 0
      trace = TracePoint.new(:call) { |tp| override_calls += 1 if tp.defined_class == ImageProcessingVipsSharpenDefault }
      trace.enable do
        expect { ImageProcessing::Vips.source(source).thumbnail(10, 10).call }
          .to raise_error(Vips::Error, /unable to call thumbnail/)
      end
      expect(override_calls).to eq(0)
    end
  end

  describe "loaders" do
    it "still loads every raster format the app accepts" do
      { "photo.jpg" => "jpegload", "photo.png" => "pngload", "photo.webp" => "webpload", "photo.gif" => "gifload" }.each do |name, loader|
        expect(Vips::Image.new_from_file(write_image(name)).get("vips-loader")).to eq(loader)
      end
    end

    it "keeps libvips' untrusted loaders blocked (the native .v format)" do
      native = dir.join("untrusted.v").to_s
      Vips::Image.black(4, 4).write_to_file(native)
      expect { Vips::Image.new_from_file(native) }.to raise_error(Vips::Error)
    end
  end

  describe "every app variant through Active Storage" do
    variant_sets = %w[AVATAR_VARIANTS LOGO_VARIANTS STAMP_VARIANTS PRODUCT_IMAGE_VARIANTS NATIONAL_ID_VARIANTS]
    formats = { "jpg" => "image/jpeg", "png" => "image/png", "webp" => "image/webp", "gif" => "image/gif" }

    formats.each do |extension, content_type|
      it "processes all #{variant_sets.size} variant sets for #{content_type}, and analyzes the original" do
        path = write_image("upload.#{extension}", width: 900, height: 600, alpha: extension == "png")
        blob = ActiveStorage::Blob.create_and_upload!(io: File.open(path), filename: "upload.#{extension}", content_type: content_type)
        blob.analyze
        expect(blob.metadata).to include("width" => 900, "height" => 600)
        expect(blob).to be_variable

        variant_sets.each do |set|
          AttachmentHelper.const_get(set).each do |name, transformations|
            variant = blob.variant(transformations).processed
            image   = Vips::Image.new_from_buffer(variant.download, "")
            limit   = transformations[:resize_to_limit] || transformations[:resize_to_fill]
            expect(image.get("vips-loader")).to eq("webpload_buffer"), "#{set}.#{name}"
            expect(image.width).to be <= limit[0]
            expect(image.height).to be <= limit[1]
          end
        end
      end
    end

    it "never treats SVG logos or PDF documents as variable (served as uploaded)" do
      svg = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(%(<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>)),
                                                   filename: "logo.svg", content_type: "image/svg+xml")
      pdf = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("%PDF-1.4\n%%EOF\n"), filename: "doc.pdf", content_type: "application/pdf")
      expect(svg).not_to be_variable
      expect(pdf).not_to be_variable
    end
  end
end
