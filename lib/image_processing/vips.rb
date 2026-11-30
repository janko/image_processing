require "image_processing"
begin
  require "vips"
rescue LoadError
  raise LoadError, "ImageProcessing::Vips requires the ruby-vips gem. Please add `gem \"ruby-vips\", \"~> 2.0\"` to your Gemfile."
end

Vips.block_untrusted(true) if Vips.respond_to?(:block_untrusted) && !ENV["VIPS_BLOCK_UNTRUSTED"]

module ImageProcessing
  module Vips
    extend Chainable

    # Returns whether the given image file is processable.
    def self.valid_image?(file)
      # libvips loads truncated and corrupt images by default
      options = ::Vips.at_least_libvips?(8, 12) ? { fail_on: :error } : {}

      ::Vips::Image.new_from_file(file.path, access: :sequential, **options).avg
      true
    rescue ::Vips::Error
      false
    end

    class Processor < ImageProcessing::Processor
      accumulator :image, ::Vips::Image

      # Default sharpening mask that provides a fast and mild sharpen.
      SHARPEN_MASK = ::Vips::Image.new_from_array [[-1, -1, -1],
                                                   [-1, 32, -1],
                                                   [-1, -1, -1]], 24


      # Checks the :max_pixels loader option before processing. It's removed
      # from loader options, so that it doesn't disable resize-on-load.
      def self.call(source:, loader:, **)
        if loader.key?(:max_pixels)
          loader     = loader.dup
          max_pixels = loader.delete(:max_pixels)

          check_pixels(source, loader, max_pixels) if max_pixels
        end

        super(source:, loader:, **)
      end

      # Raises an error if the image has more pixels than the limit. Only the
      # image header is read, so this is cheap even for large images.
      def self.check_pixels(source, loader, max_pixels)
        image  = source.is_a?(::Vips::Image) ? source : load_image(source, **loader, autorot: false)
        pixels = image.width * image.height

        return if pixels <= max_pixels

        fail Error, "image has #{pixels} pixels (#{image.width}x#{image.height}), which exceeds the limit of #{max_pixels}"
      end

      # Loads the image on disk into a Vips::Image object. Accepts additional
      # loader-specific options (e.g. interlacing). Afterwards auto-rotates the
      # image to be upright.
      def self.load_image(path_or_image, loader: nil, autorot: true, **options)
        if path_or_image.is_a?(::Vips::Image)
          image = path_or_image
        else
          path = path_or_image

          if loader
            image = ::Vips::Image.public_send(:"#{loader}load", path, **options)
          else
            options = Utils.select_valid_loader_options(path, options)
            image = ::Vips::Image.new_from_file(path, **options)
          end
        end

        image = image.autorot if autorot && !options.key?(:autorotate)
        image
      end

      # See #thumbnail.
      def self.supports_resize_on_load?
        true
      end

      # Writes the Vips::Image object to disk. This starts the processing
      # pipeline defined in the Vips::Image object. Accepts additional
      # saver-specific options (e.g. quality). The saver is chosen by `format`
      # when given, otherwise by the path's extension. Saving is aborted after
      # `timeout` seconds when given.
      def self.save_image(image, path, format = nil, timeout: nil, **)
        if timeout
          with_timeout(image, timeout) { |image| write_image(image, path, format, **) }
        else
          write_image(image, path, format, **)
        end
      end

      # Kills processing of the image once it has run for the given number of
      # seconds, and raises an error instead of the one libvips raises.
      def self.with_timeout(image, seconds)
        unless image.respond_to?(:set_progress)
          fail Error, "the :timeout saver option requires ruby-vips 2.1+"
        end

        # avoid attaching the signal handler to the caller's image
        image     = image.copy
        timed_out = false
        started   = Process.clock_gettime(Process::CLOCK_MONOTONIC)

        image.set_progress(true)
        image.signal_connect("eval") do
          if !timed_out && Process.clock_gettime(Process::CLOCK_MONOTONIC) - started >= seconds
            timed_out = true
            image.set_kill(true)
          end
        end

        yield image
      rescue ::Vips::Error
        fail Error, "processing timed out after #{seconds} seconds" if timed_out
        raise
      end

      def self.write_image(image, path, format = nil, saver: nil, quality: nil, **options)
        options[:Q] = quality if quality

        if saver
          image.public_send(:"#{saver}save", path, **options)
        elsif format
          # Savers such as heifsave pick their encoding from the suffix (AV1
          # for ".avif"), so save through a target, which takes the suffix
          # separately from the path.
          saver = ::Vips.vips_foreign_find_save_target(".#{format}")
          fail ::Vips::Error, "No known saver for '#{format}'." unless saver

          filename      = ::Vips.p2str(::Vips.vips_filename_get_filename(path))
          option_string = ::Vips.p2str(::Vips.vips_filename_get_options(path))
          options       = Utils.select_valid_options(saver, options)
          image.write_to_target(::Vips::Target.new_to_file(filename), ".#{format}#{option_string}", **options)
        else
          options = Utils.select_valid_saver_options(path, options)
          image.write_to_file(path, **options)
        end
      end

      # Resizes the image to not be larger than the specified dimensions.
      def resize_to_limit(width, height, **)
        width, height = default_dimensions(width, height)
        thumbnail(width, height, size: :down, **)
      end

      # Resizes the image to fit within the specified dimensions.
      def resize_to_fit(width, height, **)
        width, height = default_dimensions(width, height)
        thumbnail(width, height, **)
      end

      # Resizes the image to fill the specified dimensions, applying any
      # necessary cropping.
      def resize_to_fill(width, height, **)
        thumbnail(width, height, crop: :centre, **)
      end

      # Resizes the image to fit within the specified dimensions and fills
      # the remaining area with the specified background color.
      def resize_and_pad(width, height, gravity: "centre", extend: nil, background: nil, alpha: nil, **)
        image = thumbnail(width, height, **)
        image = image.add_alpha if alpha && !image.has_alpha?
        image.gravity(gravity, width, height, extend:, background:)
      end

      # Resizes the image to cover the specified dimensions, without
      # cropping the excess.
      def resize_to_cover(width, height, **)
        image = self.image.is_a?(String) ? self.class.load_image(self.image) : self.image

        image_ratio = Rational(image.width, image.height)
        thumbnail_ratio = Rational(width, height)

        if image_ratio > thumbnail_ratio
          width = ::Vips::MAX_COORD
        else
          height = ::Vips::MAX_COORD
        end

        thumbnail(width, height, **, crop: :none)
      end

      # Rotates the image by an arbitrary angle.
      def rotate(degrees, **options)
        if ([90, 180, 270].include?(degrees) && options.empty?)
          rot_command = "rot#{degrees}".to_sym
          image.public_send rot_command
        else
          image.similarity(angle: degrees, **options)
        end
      end

      # Removes edges that match the background color, which defaults to the
      # color of the top-left pixel. Transparent edges are removed as well.
      def trim(threshold: 10, background: nil, **)
        # find_trim's median filter needs at least 3x3 pixels
        return image if image.width < 3 || image.height < 3

        color, alpha = trim_background(background)

        box = image.find_trim(threshold:, background: color, **)

        if image.has_alpha?
          # Flattening can make content indistinguishable from a transparent
          # background (e.g. black content on transparent black), so search
          # the alpha channel separately and combine the results.
          alpha_box = image.extract_band(image.bands - 1)
            .find_trim(threshold:, background: [alpha], **)

          box = union_box(box, alpha_box)
        end

        left, top, width, height = box

        # the whole image is background
        return image if width.zero? || height.zero?

        image.crop(left, top, width, height)
      end

      # Overlays the specified image over the current one. Supports specifying
      # composite mode, direction or offset of the overlay image.
      def composite(overlay, _mode = nil, mode: "over", gravity: "north-west", offset: nil, **)
        # if the mode argument is given, call the original Vips::Image#composite
        if _mode
          overlay = [overlay] unless overlay.is_a?(Array)
          overlay = overlay.map { |object| convert_to_image(object, "overlay") }

          return image.composite(overlay, _mode, **)
        end

        overlay = convert_to_image(overlay, "overlay")
        # add alpha channel so that #gravity can use a transparent background
        overlay = overlay.add_alpha unless overlay.has_alpha?

        # apply offset with correct gravity and make remainder transparent
        if offset
          opposite_gravity = gravity.to_s.gsub(/\w+/, "north"=>"south", "south"=>"north", "east"=>"west", "west"=>"east")
          overlay = overlay.gravity(opposite_gravity, overlay.width + offset.first, overlay.height + offset.last)
        end

        # create image-sized transparent background and apply specified gravity
        overlay = overlay.gravity(gravity, image.width, image.height)

        # apply the composition
        image.composite(overlay, mode, **)
      end

      # make metadata setter methods chainable
      def set(*args)       image.tap { |img| img.set(*args) }       end
      def set_type(*args)  image.tap { |img| img.set_type(*args) }  end
      def set_value(*args) image.tap { |img| img.set_value(*args) } end
      def remove(*args)    image.tap { |img| img.remove(*args) }    end

      private

      # Resizes the image according to the specified parameters, and sharpens
      # the resulting thumbnail.
      def thumbnail(width, height, sharpen: nil, **options)
        if self.image.is_a?(String) # path
          # resize on load
          image = ::Vips::Image.thumbnail(self.image, width, height:, **options)
        else
          # we're already calling Image#autorot when loading the image
          no_rotate = ::Vips.at_least_libvips?(8, 8) ? { no_rotate: true } : { auto_rotate: false }
          options   = no_rotate.merge(options)

          image = self.image.thumbnail_image(width, height:, **options)
        end

        if sharpen
          sharpen_mask = sharpen.is_a?(TrueClass) ? SHARPEN_MASK : sharpen
          image = image.conv(sharpen_mask, precision: :integer)
        end

        image
      end

      # Returns the background color and alpha for #trim. Defaults to the
      # top-left pixel, and takes the alpha from it when the given background
      # doesn't include it.
      def trim_background(background)
        pixel = image.getpoint(0, 0)
        background = Array(background || pixel)

        return [background, nil] unless image.has_alpha?

        alpha = background.size == image.bands ? background.last : pixel.last

        [background.first(image.bands - 1), alpha]
      end

      # Returns the smallest box containing both boxes, ignoring empty ones.
      def union_box((left1, top1, width1, height1), (left2, top2, width2, height2))
        return [left2, top2, width2, height2] if width1.zero? || height1.zero?
        return [left1, top1, width1, height1] if width2.zero? || height2.zero?

        left   = [left1, left2].min
        top    = [top1, top2].min
        right  = [left1 + width1, left2 + width2].max
        bottom = [top1 + height1, top2 + height2].max

        [left, top, right - left, bottom - top]
      end

      # Hack to allow omitting one dimension.
      def default_dimensions(width, height)
        raise Error, "either width or height must be specified" unless width || height

        [width || ::Vips::MAX_COORD, height || ::Vips::MAX_COORD]
      end

      # Converts the image on disk in various forms into a Vips::Image object,
      # auto-rotated like the source image.
      def convert_to_image(object, name)
        return object if object.is_a?(::Vips::Image)

        if object.is_a?(String)
          path = object
        elsif object.respond_to?(:to_path)
          path = object.to_path
        elsif object.respond_to?(:path)
          path = object.path
        else
          raise ArgumentError, "#{name} must be a Vips::Image, String, Pathname, or respond to #path"
        end

        ::Vips::Image.new_from_file(path).autorot
      end

      module Utils
        module_function

        # libvips uses various loaders depending on the input format.
        def select_valid_loader_options(source_path, options)
          loader = ::Vips.vips_foreign_find_load(source_path)
          loader ? select_valid_options(loader, options) : options
        end

        # Filters out unknown options for saving images.
        def select_valid_saver_options(destination_path, options)
          saver = ::Vips.vips_foreign_find_save(destination_path)
          saver ? select_valid_options(saver, options) : options
        end

        # libvips uses various loaders and savers depending on the input and
        # output image format. Each of these loaders and savers accept slightly
        # different options, so to allow the user to be able to specify options
        # for a specific loader/saver and have it ignored for other
        # loaders/savers, we do some introspection and filter out options that
        # don't exist for a particular loader or saver.
        def select_valid_options(operation_name, options)
          introspect        = ::Vips::Introspect.get(operation_name)
          operation_options = introspect.optional_input.keys.map(&:to_sym)

          options.select { |name, value| operation_options.include?(name) }
        end
      end
    end
  end
end
