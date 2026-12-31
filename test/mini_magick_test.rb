require "test_helper"
require "image_processing/mini_magick"
require "pathname"

describe "ImageProcessing::MiniMagick" do
  before do
    @portrait  = fixture_image("portrait.jpg")
    @landscape = fixture_image("landscape.jpg")
    @square = fixture_image("square.jpg")
  end

  def with_mini_magick_version(version)
    original = MiniMagick.method(:version)
    MiniMagick.define_singleton_method(:version) { Gem::Version.new(version) }
    yield
  ensure
    MiniMagick.define_singleton_method(:version, original)
  end

  it "applies imagemagick operations" do
    actual = ImageProcessing::MiniMagick.flip.call(@portrait)
    expected = Tempfile.new(["result", ".jpg"], binmode: true).tap do |tempfile|
      ImageProcessing::MiniMagick.convert_shim do |cmd|
        cmd << @portrait.path
        cmd.flip
        cmd << tempfile.path
      end
    end

    assert_similar expected, actual
  end

  it "applies thumbnail operation" do
    magick = ImageProcessing::MiniMagick.thumbnail("400x400").call(@portrait, save: false)
    assert_includes magick.args, "-thumbnail"
  end

  it "applies operations named as Object methods" do
    magick = ImageProcessing::MiniMagick.custom(&:clone).call(@portrait, save: false)
    assert_includes magick.args, "-clone"
  end

  it "applies macro operations" do
    actual = ImageProcessing::MiniMagick.resize_to_limit(400, 400).call(@portrait)
    expected = Tempfile.new(["result", ".jpg"], binmode: true).tap do |tempfile|
      ImageProcessing::MiniMagick.convert_shim do |cmd|
        cmd << @portrait.path
        cmd.resize("400x400")
        cmd << tempfile.path
      end
    end

    assert_similar expected, actual
  end

  it "applies format" do
    result = ImageProcessing::MiniMagick.convert("png").call(@portrait)
    assert_equal ".png", File.extname(result.path)
    assert_type "PNG", result
  end

  it "saves in the #convert format to a destination without an extension" do
    destination = Tempfile.new("destination")
    ImageProcessing::MiniMagick.convert("png").call(@portrait, destination: destination.path)
    assert_type "PNG", destination
  end

  it "refuses a #convert format that ImageMagick would read as more than a format" do
    destination = Tempfile.new("destination")
    pipeline = ImageProcessing::MiniMagick.convert("png:redirected-")
    assert_raises(ImageProcessing::Error) { pipeline.call(@portrait, destination: destination.path) }
  end

  it "saves in the destination's extension rather than the #convert format" do
    destination = Tempfile.new(["destination", ".jpg"])
    ImageProcessing::MiniMagick.convert("png").call(@portrait, destination: destination.path)
    assert_type "JPEG", destination
  end

  it "accepts page" do
    tiff = Tempfile.new(["file", ".tiff"])
    ImageProcessing::MiniMagick.convert_shim do |convert|
      convert.merge! [@portrait.path, @portrait.path, @portrait.path]
      convert << tiff.path
    end

    processed = ImageProcessing::MiniMagick
      .source(tiff)
      .loader(page: 0)
      .convert!("jpg")

    refute_equal 0, processed.size
  end

  if MiniMagick.version >= ImageProcessing::MiniMagick::INHERIT_FDS_MINIMUM_VERSION
    it "reads a source given as a descriptor named in inherit_fds" do
      tiff = Tempfile.new(["file", ".tiff"])
      ImageProcessing::MiniMagick.convert_shim do |convert|
        convert.merge! [@portrait.path, @portrait.path, @portrait.path]
        convert << tiff.path
      end

      File.open(tiff.path, "rb") do |file|
        processed = ImageProcessing::MiniMagick
          .source("/dev/fd/#{file.fileno}")
          .loader(loader: "tiff", page: 0, inherit_fds: [file])
          .convert!("jpg")

        assert_equal 1, MiniMagick::Image.new(processed.path).pages.size
      end
    end

    it "saves in the #convert format to a destination named as an inherited descriptor" do
      destination = Tempfile.new("destination")
      File.open(destination.path, "w+b") do |file|
        ImageProcessing::MiniMagick
          .loader(inherit_fds: [file])
          .convert("png")
          .call(@portrait, destination: "/dev/fd/#{file.fileno}")
      end
      assert_type "PNG", destination
    end

    it "applies loader, page and geometry to a source named as an inherited descriptor" do
      magick = ImageProcessing::MiniMagick
        .source("/dev/fd/3")
        .loader(inherit_fds: [@portrait], loader: "jpg", page: 0, geometry: "300x300")
        .call(save: false)

      assert_equal %W[-extract 300x300 jpg:/dev/fd/3[0] +extract -auto-orient], magick.args
    end
  else
    it "tells the caller to upgrade when the installed mini_magick predates inherit_fds" do
      error = assert_raises(LoadError) do
        ImageProcessing::MiniMagick
          .source(@portrait)
          .loader(inherit_fds: [@portrait])
          .convert!("jpg")
      end

      assert_includes error.message, MiniMagick.version.to_s
      assert_includes error.message, "5.4.0"
    end
  end

  it "names both the required and the running mini_magick version when it predates inherit_fds" do
    error = assert_raises(LoadError) do
      with_mini_magick_version("5.3.3") do
        ImageProcessing::MiniMagick
          .source(@portrait)
          .loader(inherit_fds: [@portrait])
          .convert!("jpg")
      end
    end

    assert_includes error.message, "5.3.3"
    assert_includes error.message, "5.4.0"
  end

  it "disallows split layers by default" do
    tiff = Tempfile.new(["file", ".tiff"])
    ImageProcessing::MiniMagick.convert_shim do |convert|
      convert.merge! [@portrait.path, @portrait.path, @portrait.path]
      convert << tiff.path
    end

    pipeline = ImageProcessing::MiniMagick.source(tiff).convert("jpg")

    assert_raises(ImageProcessing::Error) { pipeline.call }

    tempfile = pipeline.saver(allow_splitting: true).call
    assert_equal 0, tempfile.size
    Dir[tempfile.path.sub(/\.\w+/, '-*\0')].each do |path|
      refute_equal 0, File.size(path)
      File.delete(path)
    end
  end

  it "disallows split layers in the #convert format to a destination without an extension" do
    tiff = Tempfile.new(["file", ".tiff"])
    ImageProcessing::MiniMagick.convert_shim do |convert|
      convert.merge! [@portrait.path, @portrait.path, @portrait.path]
      convert << tiff.path
    end
    destination = Tempfile.new("destination")

    pipeline = ImageProcessing::MiniMagick.source(tiff).convert("jpg")

    assert_raises(ImageProcessing::Error) { pipeline.call(destination: destination.path) }
    assert_empty Dir["#{destination.path}-*"]
  end

  it "keeps other files whose names start with the destination name" do
    Dir.mktmpdir do |dir|
      others = ["photo-original.jpg", "photo-1.jpg"].map { |name| File.join(dir, name) }
      others.each { |path| FileUtils.cp(@portrait.path, path) }
      destination = File.join(dir, "photo.jpg")

      ImageProcessing::MiniMagick.source(@portrait).resize_to_limit(400, 400).call(destination:)

      assert_equal [destination, *others].sort, Dir[File.join(dir, "*")].sort
    end
  end

  it "deletes only the split layers when disallowing them" do
    Dir.mktmpdir do |dir|
      tiff = File.join(dir, "file.tiff")
      ImageProcessing::MiniMagick.convert_shim do |convert|
        convert.merge! [@portrait.path, @portrait.path]
        convert << tiff
      end
      other = File.join(dir, "photo-original.jpg")
      FileUtils.cp(@portrait.path, other)
      FileUtils.cp(@portrait.path, File.join(dir, "photo-0.jpg"), preserve: true) # overwritten by a layer

      assert_raises(ImageProcessing::Error) do
        ImageProcessing::MiniMagick.source(tiff).call(destination: File.join(dir, "photo.jpg"))
      end

      assert_equal [tiff, other].sort, Dir[File.join(dir, "*")].sort
    end
  end

  it "allows resizing images without extension" do
    result1 = Tempfile.new("image") # no file extension

    ImageProcessing::MiniMagick
      .source(@portrait)
      .resize_to_limit(400, 400)
      .call(destination: result1.path)

    result2 = ImageProcessing::MiniMagick
      .source(@portrait)
      .resize_to_limit!(400, 400)

    assert_similar result2, result1
  end

  it "accepts geometry" do
    pipeline = ImageProcessing::MiniMagick.source(@portrait)
    assert_dimensions [300, 400], pipeline.loader(geometry: "400x400").call
    assert_dimensions [300, 400], pipeline.loader(page: 0, geometry: "400x400").call

    magick = pipeline.loader(geometry: "400x400").call(save: false)
    assert_equal %W[#{@portrait.path}[400x400] -auto-orient], magick.args
  end

  it "auto orients by default" do
    result = ImageProcessing::MiniMagick.call(fixture_image("rotated.jpg"))
    assert_dimensions [600, 800], result

    result = ImageProcessing::MiniMagick.loader(auto_orient: false).call(fixture_image("rotated.jpg"))
    assert_dimensions [800, 600], result
  end

  it "applies loader options" do
    result = ImageProcessing::MiniMagick.loader(loader: "jpg").call(@portrait)
    assert_type "JPEG", result

    result = ImageProcessing::MiniMagick.loader(define: { jpeg: { size: "200x200" } }).call(@portrait)
    assert_operator MiniMagick::Image.new(result.path).width, :<, 600

    result = ImageProcessing::MiniMagick.loader(geometry: "100x100").call(@portrait)
    assert_dimensions [75, 100], result
  end

  it "applies saver options" do
    result = ImageProcessing::MiniMagick.saver(define: { jpeg: { fancy_unsampling: "off", extent: "20KB" } }).call(@portrait)
    assert_operator result.size, :<, 20*1024

    result = ImageProcessing::MiniMagick.saver(set: ["comment", "This is a comment"]).call(@portrait)
    assert_equal "This is a comment", MiniMagick::Image.new(result.path).data["properties"]["comment"]
  end

  it "does not execute Kernel#system passed as a loader option" do
    canary = Tempfile.new("canary")
    File.delete(canary.path)

    assert_raises(StandardError) do
      ImageProcessing::MiniMagick.loader(system: "touch #{canary.path}").call(@portrait)
    end

    refute File.exist?(canary.path), "Kernel#system was invoked via loader option"
  end

  it "does not execute Kernel#system passed as a saver option" do
    canary = Tempfile.new("canary")
    File.delete(canary.path)

    assert_raises(StandardError) do
      ImageProcessing::MiniMagick.saver(system: "touch #{canary.path}").call(@portrait)
    end

    refute File.exist?(canary.path), "Kernel#system was invoked via saver option"
  end

  it "allows CLI options that are named like private Ruby methods" do
    # Kernel#format and Kernel#print are private, so they can't be called via
    # public_send and should be forwarded to ImageMagick as -format/-print.
    magick = ImageProcessing::MiniMagick
      .source(@portrait)
      .apply(format: "%w")
      .print("%h")
      .call(save: false)

    assert_includes magick.args.each_cons(2).to_a, ["-format", "%w"]
    assert_includes magick.args.each_cons(2).to_a, ["-print", "%h"]
  end

  it "does not dispatch to unsafe public methods passed as loader/saver options" do
    # public_send blocks private methods like Kernel#system, but public
    # metaprogramming methods (#instance_eval, #send, ...) need the extra guard.
    unsafe_options = [
      { instance_eval: "`touch #{@canary_path = Tempfile.new("canary").path}`" },
      { send: ["system", "touch #{@canary_path}"] },
      { try: ["instance_eval", "`touch #{@canary_path}`"] },
    ]

    unsafe_options.each do |option|
      File.delete(@canary_path) if File.exist?(@canary_path)

      assert_raises(ImageProcessing::Error) do
        ImageProcessing::MiniMagick.loader(**option).call(@portrait)
      end
      refute File.exist?(@canary_path), "unsafe loader option executed: #{option.inspect}"

      assert_raises(ImageProcessing::Error) do
        ImageProcessing::MiniMagick.saver(**option).call(@portrait)
      end
      refute File.exist?(@canary_path), "unsafe saver option executed: #{option.inspect}"
    end
  end

  it "applies blocks to operations" do
    magick = ImageProcessing::MiniMagick
      .source(@portrait)
      .stack { |stack| stack.foo("bar") }
      .call(save: false)

    assert_equal %W[#{@portrait.path} -auto-orient ( -foo bar )], magick.args
  end

  it "accepts magick object as source" do
    magick = ImageProcessing::MiniMagick.convert_shim
    magick << fixture_image("rotated.jpg").path
    result = ImageProcessing::MiniMagick.source(magick).call
    assert_dimensions [600, 800], result
  end

  describe ".valid_image?" do
    it "returns true for correct images" do
      assert ImageProcessing::MiniMagick.valid_image?(@portrait)
      assert ImageProcessing::MiniMagick.valid_image?(copy_to_tempfile(@portrait)) # no extension
    end

    it "returns false for invalid images" do
      refute ImageProcessing::MiniMagick.valid_image?(fixture_image("invalid.jpg"))
      refute ImageProcessing::MiniMagick.valid_image?(copy_to_tempfile(fixture_image("invalid.jpg"))) # no extension
    end
  end

  describe "#resize_to_limit" do
    before do
      @pipeline = ImageProcessing::MiniMagick.source(@portrait)
    end

    it "srinks image to fit the specified dimensions" do
      assert_dimensions [300, 400], @pipeline.resize_to_limit!(400, 400)
    end

    it "doesn't enlarge image if it's smaller than specified dimensions" do
      assert_dimensions [600, 800], @pipeline.resize_to_limit!(1000, 1000)
    end

    it "doesn't require both dimensions" do
      assert_dimensions [300, 400], @pipeline.resize_to_limit!(300, nil)
      assert_dimensions [600, 800], @pipeline.resize_to_limit!(800, nil)

      assert_dimensions [300, 400], @pipeline.resize_to_limit!(nil, 400)
      assert_dimensions [600, 800], @pipeline.resize_to_limit!(nil, 1000)
    end

    it "produces correct image" do
      expected = fixture_image("limit.jpg")
      assert_similar expected, @pipeline.resize_to_limit!(400, 400)
    end

    it "accepts sharpening options" do
      sharpened = @pipeline.resize_to_limit!(400, 400, sharpen: { sigma: 1 })
      normal    = @pipeline.resize_to_limit!(400, 400, sharpen: false)
      assert sharpened.size > normal.size, "Expected sharpened thumbnail to have bigger filesize than not sharpened thumbnail"
    end
  end

  describe "#resize_to_fit" do
    before do
      @pipeline = ImageProcessing::MiniMagick.source(@portrait)
    end

    it "shrinks image to fit specified dimensions" do
      assert_dimensions [300, 400], @pipeline.resize_to_fit!(400, 400)
    end

    it "enlarges image if it's smaller than given dimensions" do
      assert_dimensions [750, 1000], @pipeline.resize_to_fit!(1000, 1000)
    end

    it "doesn't require both dimensions" do
      assert_dimensions [300, 400],  @pipeline.resize_to_fit!(300, nil)
      assert_dimensions [750, 1000], @pipeline.resize_to_fit!(750, nil)

      assert_dimensions [300, 400],  @pipeline.resize_to_fit!(nil, 400)
      assert_dimensions [750, 1000], @pipeline.resize_to_fit!(nil, 1000)
    end

    it "produces correct image" do
      expected = fixture_image("fit.jpg")
      assert_similar expected, @pipeline.resize_to_fit!(400, 400)
    end

    it "accepts sharpening options" do
      sharpened = @pipeline.resize_to_fit!(400, 400, sharpen: { sigma: 1 })
      normal    = @pipeline.resize_to_fit!(400, 400, sharpen: false)
      assert sharpened.size > normal.size, "Expected sharpened thumbnail to have bigger filesize than not sharpened thumbnail"
    end
  end

  describe "#resize_to_fill" do
    before do
      @pipeline = ImageProcessing::MiniMagick.source(@portrait)
    end

    it "resizes and crops the image to fill out the given dimensions" do
      assert_dimensions [400, 400], @pipeline.resize_to_fill!(400, 400)
    end

    it "enlarges image and crops it if it's smaller than given dimensions" do
      assert_dimensions [1000, 1000], @pipeline.resize_to_fill!(1000, 1000)
    end

    it "produces correct image" do
      expected = fixture_image("fill.jpg")
      assert_similar expected, @pipeline.resize_to_fill!(400, 400)
    end

    it "accepts gravity" do
      centre    = @pipeline.resize_to_fill!(400, 400)
      northwest = @pipeline.resize_to_fill!(400, 400, gravity: "NorthWest")
      refute_similar centre, northwest
    end

    it "accepts sharpening options" do
      sharpened = @pipeline.resize_to_fill!(400, 400, sharpen: { sigma: 1 })
      normal    = @pipeline.resize_to_fill!(400, 400, sharpen: false)
      assert sharpened.size > normal.size, "Expected sharpened thumbnail to have bigger filesize than not sharpened thumbnail"
    end
  end

  describe "#resize_and_pad" do
    before do
      @pipeline = ImageProcessing::MiniMagick.source(@portrait)
    end

    it "resizes and fills out the remaining space to fill out the given dimensions" do
      assert_dimensions [400, 400], @pipeline.resize_and_pad!(400, 400)
    end

    it "enlarges image and fills out the remaining space to fill out the given dimensions" do
      assert_dimensions [1000, 1000], @pipeline.resize_and_pad!(1000, 1000)
    end

    it "produces correct image" do
      expected = fixture_image("pad.png")
      assert_similar expected, @pipeline.convert("png").resize_and_pad!(400, 400)

      png = @pipeline.convert!("png")
      assert_similar expected, @pipeline.source(png).resize_and_pad!(400, 400)
    end

    it "produces correct image when enlarging" do
      @pipeline = ImageProcessing::MiniMagick.source(@landscape)
      expected = fixture_image("pad-large.jpg")
      assert_similar expected, @pipeline.resize_and_pad!(1000, 1000, background: "green")
    end

    it "accepts gravity" do
      centre    = @pipeline.resize_and_pad!(400, 400)
      northwest = @pipeline.resize_and_pad!(400, 400, gravity: "NorthWest")
      refute_similar centre, northwest
    end

    it "accepts background color" do
      variants = [
        @pipeline.resize_and_pad!(400, 400, background: [0, 255, 127]),
        @pipeline.resize_and_pad!(400, 400, background: [0, 255, 127, 1.0]),
        @pipeline.resize_and_pad!(400, 400, background: "SpringGreen"),
      ]

      variants.combination(2).each do |image1, image2|
        assert_similar image1, image2
      end
    end

    it "raises ArgumentError on invalid :background values" do
      assert_raises(ArgumentError) { @pipeline.resize_and_pad!(400, 400, background: [0, 0]) }
      assert_raises(ArgumentError) { @pipeline.resize_and_pad!(400, 400, background: [1, 1, 1, 1, 1]) }
      assert_raises(ArgumentError) { @pipeline.resize_and_pad!(400, 400, background: 1) }
    end

    it "defaults background color to transparent" do
      transparent = @pipeline.resize_and_pad!(400, 400, background: :transparent)
      default     = @pipeline.resize_and_pad!(400, 400)
      assert_similar transparent, default
    end

    it "accepts sharpening options" do
      sharpened = @pipeline.resize_and_pad!(400, 400, sharpen: { sigma: 1 })
      normal    = @pipeline.resize_and_pad!(400, 400, sharpen: false)
      assert sharpened.size > normal.size, "Expected sharpened thumbnail to have bigger filesize than not sharpened thumbnail"
    end
  end

  describe "#resize_to_cover" do
    before do
      @portrait_pipeline = ImageProcessing::MiniMagick.source(@portrait)
      @landscape_pipeline = ImageProcessing::MiniMagick.source(@landscape)
      @square_pipeline = ImageProcessing::MiniMagick.source(@square)
    end

    it "resizes the portrait image to fill out the given landscape dimensions" do
      assert_dimensions [300, 400], @portrait_pipeline.resize_to_cover!(300, 200)
    end

    it "resizes the portrait image to fill out the given portrait dimensions" do
      assert_dimensions [225, 300], @portrait_pipeline.resize_to_cover!(200, 300)
    end

    it "resizes the portrait image to fill out the given square dimensions" do
      assert_dimensions [300, 400], @portrait_pipeline.resize_to_cover!(300, 300)
    end

    it "resizes the landscape image to fill out the given portrait dimensions" do
      assert_dimensions [400, 300], @landscape_pipeline.resize_to_cover!(200, 300)
    end

    it "resizes the landscape image to fill out the given landscape dimensions" do
      assert_dimensions [300, 225], @landscape_pipeline.resize_to_cover!(300, 200)
    end

    it "resizes the landscape image to fill out the given square dimensions" do
      assert_dimensions [400, 300], @landscape_pipeline.resize_to_cover!(300, 300)
    end

    it "resizes the square image to fill out the given portrait dimensions" do
      assert_dimensions [300, 300], @square_pipeline.resize_to_cover!(200, 300)
    end

    it "resizes the square image to fill out the given landscape dimensions" do
      assert_dimensions [300, 300], @square_pipeline.resize_to_cover!(300, 200)
    end

    it "resizes the square image to fill out the given square dimensions" do
      assert_dimensions [300, 300], @square_pipeline.resize_to_cover!(300, 300)
    end

    it "produces correct image" do
      expected = fixture_image("cover.jpg")
      assert_similar expected, @portrait_pipeline.resize_to_cover!(300, 200)
    end

    it "accepts sharpening options" do
      sharpened = @portrait_pipeline.resize_to_cover!(400, 400, sharpen: { sigma: 1 })
      normal    = @portrait_pipeline.resize_to_cover!(400, 400, sharpen: false)
      assert sharpened.size > normal.size, "Expected sharpened thumbnail to have bigger filesize than not sharpened thumbnail"
    end
  end

  describe "#crop" do
    before do
      @pipeline = ImageProcessing::MiniMagick.source(@portrait)
    end

    it "accepts geometry argument" do
      assert_dimensions [300, 300], @pipeline.crop!("300x300+0+0")
    end

    it "accepts top, left, width, height arguments" do
      assert_dimensions [300, 300], @pipeline.crop!(0, 0, 300, 300)
    end

    it "fits the canvas to the cropped area" do
      result = @pipeline.convert("gif").crop!(20, 50, 300, 300)
      assert_equal "300x300+0+0", MiniMagick::Image.new(result.path)["%g"]
    end
  end

  describe "#rotate" do
    before do
      @pipeline = ImageProcessing::MiniMagick.source(@portrait)
    end

    it "rotates the image by specified number of degrees" do
      assert_dimensions [600, 800], @pipeline.rotate!(0)
      assert_dimensions [800, 600], @pipeline.rotate!(90)
      assert_dimensions [600, 800], @pipeline.rotate!("180")
      assert_dimensions [800, 600], @pipeline.rotate!(-90)
    end

    it "accepts background color" do
      variants = [
        @pipeline.rotate!(45, background: [0, 255, 127]),
        @pipeline.rotate!(45, background: [0, 255, 127, 1.0]),
        @pipeline.rotate!(45, background: "SpringGreen"),
      ]

      variants.combination(2).each do |image1, image2|
        assert_similar image1, image2
      end
    end

    it "raises ArgumentError on invalid :background values" do
      assert_raises(ArgumentError) { @pipeline.rotate!(45, background: [0, 0]) }
      assert_raises(ArgumentError) { @pipeline.rotate!(45, background: [1, 1, 1, 1, 1]) }
      assert_raises(ArgumentError) { @pipeline.rotate!(45, background: 1) }
    end

    it "accepts transparent background color" do
      transparent = @pipeline.rotate!(45, background: :transparent)
      default     = @pipeline.rotate!(45, background: "rgba(255,255,255,0.0)")
      assert_similar transparent, default
    end
  end

  describe "#composite" do
    before do
      @pipeline = ImageProcessing::MiniMagick.source(@portrait)
    end

    it "generates the correct composite command" do
      result = @pipeline.composite!(@landscape, mode: :over, gravity: "north-west", offset: [0, 0])
      assert_similar fixture_image("composited.jpg"), result
    end

    it "accepts String, Pathname and #path object for overlay" do
      magick = @pipeline.composite(@landscape).call(save: false)
      assert_includes magick.args, @landscape.path

      magick = @pipeline.composite(@landscape.path).call(save: false)
      assert_includes magick.args, @landscape.path

      magick = @pipeline.composite(Pathname(@landscape.path)).call(save: false)
      assert_includes magick.args, @landscape.path

      assert_raises(ArgumentError) { @pipeline.composite!(nil) }
    end

    it "accepts String, Pathname and #path object for mask" do
      magick = @pipeline.composite(@landscape, mask: @landscape).call(save: false)
      assert_includes magick.args, @portrait.path

      magick = @pipeline.composite(@landscape, mask: @landscape.path).call(save: false)
      assert_includes magick.args, @landscape.path

      magick = @pipeline.composite(@landscape, mask: Pathname(@landscape.path)).call(save: false)
      assert_includes magick.args, @landscape.path

      assert_raises(ArgumentError) { @pipeline.composite!(@landscape, mask: :invalid) }
    end

    it "accepts :mode" do
      magick = @pipeline.composite(@landscape, mode: "Over").call(save: false)
      assert_equal %W[-compose Over -composite], magick.args[3..-1]
    end

    it "accepts :gravity" do
      magick = @pipeline.composite(@landscape, gravity: "Center").call(save: false)
      assert_equal %W[-gravity Center -composite], magick.args[3..-1]
    end

    it "accepts :offset" do
      magick = @pipeline.composite(@landscape, offset: [5, -15]).call(save: false)
      assert_equal %W[-geometry +5-15 -composite], magick.args[3..-1]
    end

    it "accepts :args" do
      magick = @pipeline.composite(@landscape, mode: "blend", args: "50,50").call(save: false)
      assert_equal %W[-compose blend -define compose:args=50,50 -composite], magick.args[3..-1]
    end

    it "accepts a block" do
      magick = @pipeline.composite(@landscape, &:negate).call(save: false)
      assert_equal %W[-negate -composite], magick.args[3..-1]
    end

    it "has default behaviour without arguments" do
      result1 = @pipeline.append(@landscape.path).composite!
      result2 = @pipeline.composite!(@landscape.path)

      assert_similar result1, result2
    end
  end

  describe "#define" do
    it "adds -define options from a Hash" do
      magick = ImageProcessing::MiniMagick
        .source(@portrait)
        .define(png: { compression_level: 8, format: "png8" })
        .call(save: false)

      assert_equal %W[-define png:compression-level=8 -define png:format=png8], magick.args[2..-1]
    end

    it "adds -define options from a String" do
      magick = ImageProcessing::MiniMagick
        .source(@portrait)
        .define("png:compression-level=8")
        .call(save: false)

      assert_equal %W[-define png:compression-level=8], magick.args[2..-1]
    end
  end

  describe "#limits" do
    it "adds resource limits" do
      pipeline = ImageProcessing::MiniMagick.limits(width: 1).source(@portrait)
      exception = assert_raises(MiniMagick::Error) { pipeline.call }
      assert_includes exception.message, "limit"
    end
  end

  describe "#append" do
    it "appends CLI arguments" do
      actual = ImageProcessing::MiniMagick.append("-resize", "400x400").call(@portrait)
      expected = Tempfile.new(["result", ".jpg"], binmode: true).tap do |tempfile|
        ImageProcessing::MiniMagick.convert_shim do |cmd|
          cmd << @portrait.path
          cmd.resize("400x400")
          cmd << tempfile.path
        end
      end

      assert_similar expected, actual
    end

    it "still supports -append" do
      result = ImageProcessing::MiniMagick.append("wizard:").append.call(@portrait)
      assert_dimensions [600, 1440], result
    end
  end
end
