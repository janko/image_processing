# ImageProcessing::Vips

The `ImageProcessing::Vips` module contains processing macros that use the
[ruby-vips] gem.

## Contents

* [Installation](#installation)
* [Usage](#usage)
  * [Resize-on-load](#resize-on-load)
  * [Untrusted loaders](#untrusted-loaders)
  * [Large and slow images](#large-and-slow-images)
  * [Memory usage](#memory-usage)
* [Methods](#methods)
  * [`.valid_image?`](#valid_image)
  * [`#resize_to_limit`](#resize_to_limit)
  * [`#resize_to_fit`](#resize_to_fit)
  * [`#resize_to_fill`](#resize_to_fill)
  * [`#resize_and_pad`](#resize_and_pad)
  * [`#resize_to_cover`](#resize_to_cover)
  * [`#crop`](#crop)
  * [`#trim`](#trim)
  * [`#rotate`](#rotate)
  * [`#composite`](#composite)
  * [`#convert`](#convert)
  * [`#method_missing`](#method_missing)
  * [`#custom`](#custom)
  * [`#loader`](#loader)
  * [`#saver`](#saver)
  * [`#apply`](#apply)
* [Sharpening](#sharpening)

## Installation

You will need to install [libvips] before using this module:

```sh
$ brew install vips
```

If you're using something other than Homebrew, see the [installation
instructions] for more details.

NOTE: libvips 8.6 or higher is required.

Then add the [ruby-vips] gem to your Gemfile:

```rb
gem "ruby-vips", "~> 2.0"
```

## Usage

```rb
require "image_processing/vips"

processed = ImageProcessing::Vips
  .source(image)
  .resize_to_limit(400, 400)
  .saver(keep: :none) # strip metadata
  .call

processed #=> #<Tempfile:/var/folders/.../image_processing20180316-18446-1j247h6.png>
```

### Resize-on-load

If you're resizing, it's highly recommended to have `#resize_*` as the first
operation in the chain. That way the processor can perform resize-on-load
(using [`vips_thumbnail()`]), which speeds up resizing significantly, and in
certain cases even makes it more accurate.

```rb
# BAD: cannot utilize resize-on-load
ImageProcessing::Vips
  .source(image)
  .colourspace(:grey16)
  .resize_to_limit(400, 400)

# GOOD: utilizes resize-on-load
ImageProcessing::Vips
  .source(image)
  .resize_to_limit(400, 400)
  .colourspace(:grey16)
```

Resize-on-load is only possible when the source is a file path (not a
`Vips::Image` object) and no `#loader` options were specified. Otherwise the
image is loaded first and then resized with [`Vips::Image#thumbnail_image`].

If your image isn't on disk, you can resize it on load yourself with
[`Vips::Image.thumbnail_source`] and pass the result as the source:

```rb
source = Vips::Source.new_from_memory(image_data) # or any other Vips::Source
image  = Vips::Image.thumbnail_source(source, 400, height: 400, size: :down)

ImageProcessing::Vips
  .source(image)
  .colourspace(:grey16)
  # ...
```

### Untrusted loaders

This gem automatically [blocks all untrusted operations][block
untrusted] on libvips 8.13+ (when the installed ruby-vips version supports it).
This means that formats like SVGs and PDFs can't be
processed by default, as they're considered to be more vulnerable to attack
vectors.

If you want to accept all available formats, you can disable this safeguard to allow all operations:

```rb
require "image_processing/vips"
# ...
# must be called after `image_processing/vips` has been required
Vips.block_untrusted(false)
```

If the `VIPS_BLOCK_UNTRUSTED` environment variable is set, this gem leaves the
setting to libvips, which then blocks untrusted operations on its own.

### Large and slow images

A small file can decode into a huge image (a "decompression bomb"), which can
exhaust memory and CPU. When processing images uploaded by users, you can
limit the number of pixels an image may have with the `:max_pixels` loader
option:

```rb
ImageProcessing::Vips
  .loader(max_pixels: 16383 * 16383) # same default limit as sharp
  .resize_to_limit(400, 400)
  .call(image) #~> ImageProcessing::Error: image has ... pixels, which exceeds the limit of ...
```

Only the image header is read for this check, and unlike other loader options
it doesn't disable [resize-on-load].

You can also abort processing that takes too long with the `:timeout` saver
option, given in seconds:

```rb
ImageProcessing::Vips
  .saver(timeout: 10)
  .resize_to_limit(400, 400)
  .call(image) #~> ImageProcessing::Error: processing timed out after 10 seconds
```

The timeout covers the saving step, which is where libvips does the actual
processing. It requires ruby-vips 2.1+.

### Memory usage

libvips processes images using multiple threads, and with glibc's memory
allocator (used on most Linux distributions) this can cause memory
fragmentation, which shows up as the process's memory growing over time. If
you notice this in long-running processes such as Puma or Sidekiq, either
limit the number of glibc's memory arenas, or switch to jemalloc:

```sh
MALLOC_ARENA_MAX=2 bundle exec puma # or
LD_PRELOAD=/usr/lib/x86_64-linux-gnu/libjemalloc.so.2 bundle exec puma
```

You can further reduce memory usage at the cost of speed by lowering the
number of threads libvips uses per image, and the size of its operation cache:

```rb
Vips.concurrency_set(1)      # threads per image (defaults to the number of CPU cores)
Vips.cache_set_max(0)        # disable the operation cache
```

Since these settings are global, this gem doesn't change them for you.

## Methods

#### `.valid_image?`

Tries to calculate the image average using sequential access, and returns
`true` if no exception was raised, otherwise returns `false`. On libvips 8.12+
truncated and corrupt images are considered invalid as well. The given file
needs to respond to `#path`.

```rb
ImageProcessing::Vips.valid_image?(normal_image)  #=> true
ImageProcessing::Vips.valid_image?(invalid_image) #=> false
```

#### `#resize_to_limit`

Downsizes the image to fit within the specified dimensions while retaining the
original aspect ratio. Will only resize the image if it's larger than the
specified dimensions.

```rb
pipeline = ImageProcessing::Vips.source(image) # 600x800

result = pipeline.resize_to_limit!(400, 400)

Vips::Image.new_from_file(result.path).size #=> [300, 400]
```

It's possible to omit one dimension, in which case the image will be resized
only by the provided dimension.

```rb
pipeline.resize_to_limit!(400, nil)
# or
pipeline.resize_to_limit!(nil, 400)
```

Any additional options are forwarded to [`Vips::Image.thumbnail`] (or
[`Vips::Image#thumbnail_image`] when resize-on-load isn't possible):

```rb
pipeline.resize_to_limit!(400, 400, linear: true)
```

See [`vips_thumbnail()`] for more details.

#### `#resize_to_fit`

Resizes the image to fit within the specified dimensions while retaining the
original aspect ratio. Will downsize the image if it's larger than the
specified dimensions or upsize if it's smaller.

```rb
pipeline = ImageProcessing::Vips.source(image) # 600x800

result = pipeline.resize_to_fit!(400, 400)

Vips::Image.new_from_file(result.path).size #=> [300, 400]
```

It's possible to omit one dimension, in which case the image will be resized
only by the provided dimension.

```rb
pipeline.resize_to_fit!(400, nil)
# or
pipeline.resize_to_fit!(nil, 400)
```

Any additional options are forwarded to [`Vips::Image.thumbnail`] (or
[`Vips::Image#thumbnail_image`] when resize-on-load isn't possible):

```rb
pipeline.resize_to_fit!(400, 400, linear: true)
```

See [`vips_thumbnail()`] for more details.

#### `#resize_to_fill`

Resizes the image to fill the specified dimensions while retaining the original
aspect ratio. If necessary, will crop the image in the larger dimension.

```rb
pipeline = ImageProcessing::Vips.source(image) # 600x800

result = pipeline.resize_to_fill!(400, 400)

Vips::Image.new_from_file(result.path).size #=> [400, 400]
```

Any additional options are forwarded to [`Vips::Image.thumbnail`] (or
[`Vips::Image#thumbnail_image`] when resize-on-load isn't possible):

```rb
pipeline.resize_to_fill!(400, 400, crop: :attention) # smart crop
```

The `:crop` option is `:centre` by default. Acceptable values are `:none`,
`:centre`, `:entropy`, `:attention`, and on libvips 8.8+ also `:low` and
`:high`, which respectively position the crop box at the low end and high end
of the axis that needs cropping. On libvips versions prior to 8.8 you can still
get this behaviour, it just requires [some work][crop high low].

See [`vips_thumbnail()`] for more details.

#### `#resize_and_pad`

Resizes the image to fit within the specified dimensions while retaining the
original aspect ratio. If necessary, will pad the remaining area with
transparent color if source image has alpha channel, black otherwise.

```rb
pipeline = ImageProcessing::Vips.source(image) # 600x800

result = pipeline.resize_and_pad!(400, 400)

Vips::Image.new_from_file(result.path).size #=> [400, 400]
```

If you're converting from a format that doesn't support transparent colors
(e.g. JPEG) to a format that does (e.g. PNG), setting `:alpha` to `true` will
add the alpha channel to the image:

```rb
pipeline.resize_and_pad!(400, 400, alpha: true)
```

The `:extend` and `:background` options are also accepted and are
forwarded to [`Vips::Image#gravity`]:

```rb
pipeline.resize_and_pad!(400, 400, extend: :copy)
```

The `:gravity` option can be used to specify the [direction] where the source
image will be positioned (defaults to `"centre"`).

```rb
pipeline.resize_and_pad!(400, 400, gravity: "north-west")
```

Any additional options are forwarded to [`Vips::Image.thumbnail`] (or
[`Vips::Image#thumbnail_image`] when resize-on-load isn't possible):

```rb
pipeline.resize_and_pad!(400, 400, linear: true)
```

See [`vips_thumbnail()`] and [`vips_gravity()`] for more details.

#### `#resize_to_cover`

Resizes the image to cover the specified dimensions while retaining the
original aspect ratio. The overflowing areas will not be cropped.

```rb
pipeline = ImageProcessing::Vips.source(image) # 600x800

result = pipeline.resize_to_cover!(300, 300)

Vips::Image.new_from_file(result.path).size #=> [300, 400]
```

Both dimensions are required. Any additional options (except `:crop`) are
forwarded to [`Vips::Image#thumbnail_image`]:

```rb
pipeline.resize_to_cover!(400, 400, linear: true)
```

See [`vips_thumbnail()`] for more details.

#### `#crop`

Extracts an area from an image. The first two arguments are left & top edges of
area to extract, while the last two arguments are the width & height of area to
extract:

```rb
ImageProcessing::Vips
  .crop(20, 50, 300, 300) # extracts 300x300 area with top-left edge 20,50
```

This calls `Vips::Image#crop` (an alias for `#extract_area`), so the area has
to be fully contained within the image.

#### `#trim`

Removes edges that match the background color, which is useful for normalizing
images such as product photos or logos that come with varying amounts of empty
space around them.

```rb
ImageProcessing::Vips
  .trim
  .resize_and_pad(400, 400)
  # ...
```

The background color defaults to the color of the top-left pixel, and can be
specified with `:background`:

```rb
ImageProcessing::Vips
  .trim(background: [255, 255, 255]) # trims white edges
```

Pixels are considered background when they differ from it by less than
`:threshold` (default `10`). It's measured in pixel values (e.g. 0–255 for
8-bit images), not in percentages like ImageMagick's `-fuzz`.

```rb
ImageProcessing::Vips
  .trim(threshold: 30) # trims edges with more noise
```

Transparent edges are trimmed as well. When the image has an alpha channel,
its background is taken from the top-left pixel, unless the given background
includes it (e.g. `[255, 255, 255, 0]`). If the whole image matches the
background, it's returned unchanged.

Any additional options are forwarded to [`vips_find_trim()`], such as
`:line_art` for disabling noise filtering on synthetic images (libvips 8.15+):

```rb
ImageProcessing::Vips
  .trim(line_art: true)
```

Trimming reads the whole image, so it doesn't work with sequential access
(`loader(access: :sequential)`). It's best applied before resizing, so that
edges are found at full resolution.

#### `#rotate`

Rotates the image by the specified angle. Rotating by 90, 180 or 270 degrees
without any options uses the lossless `#rot90`/`#rot180`/`#rot270`.

```rb
ImageProcessing::Vips
  .rotate(90)
  # ...
```

For degrees that are not a multiple of 90, you can also specify a background
color for the empty triangles in the corners, left over from rotating the image.

```rb
ImageProcessing::Vips
  .rotate(45, background: [0, 0, 0])
  # ...
```

All other options are forwarded to [`Vips::Image#similarity`]. See
[`vips_similarity()`] for more details.

#### `#composite`

Blends the image with the specified image. One use case for this can be
applying a [watermark].

```rb
ImageProcessing::Vips
  .composite(overlay)
  # ...
```

The overlay can be a `String`, `Pathname`, object that responds to `#path`, or
a `Vips::Image`. Overlays loaded from files are auto-rotated like the source
image, so that they're composited upright.

The [blend mode] can be specified via the `:mode` option (defaults to `"over"`).

```rb
composite(overlay, mode: "atop")
```

The [direction] of the overlayed image can be controlled via the `:gravity`
option (defaults to `"north-west"`), and its position relative to that
direction via the `:offset` option, given as `[x, y]`:

```rb
composite(overlay, gravity: "south-east")
composite(overlay, gravity: "north-west", offset: [55, 55])
```

Any additional options are forwarded to [`Vips::Image#composite`].

```rb
composite(overlay, premultiplied: true)
```

You can still invoke `Vips::Image#composite` directly by passing the blend mode
as the second argument. In that case the overlay can also be an array of
images, and `:gravity`/`:offset` are not applied:

```rb
composite(overlay, :over) # calls Vips::Image#composite
composite([overlay1, overlay2], [:over, :atop])
```

See [`vips_composite()`] for more details.

#### `#convert`

Specifies the output format.

```rb
pipeline = ImageProcessing::Vips.source(image)

result = pipeline.convert!("png")

File.extname(result.path)
#=> ".png"
```

By default the original format is retained when writing the image to a file. If
the source file doesn't have a file extension (or the source is a `Vips::Image`
object), the format will default to JPEG.

When a destination path is given, its extension determines the format. When
the destination path has no extension, as with a `/dev/fd/N` path, the format
passed to `#convert` is used instead.

NOTE: libvips can save to GIF natively only since version 8.12. On older
versions, saving to GIF requires libvips to be compiled with ImageMagick
support.

#### `#method_missing`

Any unknown methods will be delegated to [`Vips::Image`]. The metadata methods
`#set`, `#set_type`, `#set_value` and `#remove`, which normally mutate the image
and return `nil`, are made chainable by returning the image.

```rb
ImageProcessing::Vips
  .crop(0, 0, 300, 300)
  .invert
  .set("icc-profile-data", custom_profile)
  .remove("xmp-data")
  .gaussblur(2)
  # ...
```

#### `#custom`

Yields the intermediary `Vips::Image` object. If the block return value is a
`Vips::Image` object it will be used in further processing, otherwise if `nil`
is returned the original `Vips::Image` object will be used.

```rb
ImageProcessing::Vips
  .custom { |image| image + image.invert if invert? }
  # ...
```

#### `#loader`

Specifies options that will be forwarded to [`Vips::Image.new_from_file`].

```rb
ImageProcessing::Vips
  .loader(access: :sequential)
  # ...
```

By default libvips loads truncated and corrupt images, and fills in the missing
parts. To raise an error instead, use the `:fail_on` loader option (libvips
8.12+):

```rb
ImageProcessing::Vips
  .loader(fail_on: :error) # or :truncated, :warning
  # ...
```

If the `#loader` clause is specified multiple times, the options are merged.

```rb
ImageProcessing::Vips
  .loader(page: 0)
  .loader(dpi: 300)

# resolves to

ImageProcessing::Vips
  .loader(page: 0, dpi: 300)
```

See [`vips_jpegload()`], [`vips_pngload()`] etc. for more details on
format-specific load options. Any provided options that are not defined for a
specific loader will be ignored.

Note that specifying any loader options disables [resize-on-load], except for
`:max_pixels` (see [Large and slow images](#large-and-slow-images)).

By default, libvips will select the appropriate loader based on the type of the
source image. If libvips fails to determine the type of the source image, you
can force a specific loader:

```rb
ImageProcessing::Vips
  .loader(loader: :svg) # calls `Vips::Image.svgload`
  # ...
```

When a specific loader is forced, options are passed to it as is, without
filtering out unknown ones.

An additional `:autorot` option is accepted to specify whether
[`vips_autorot()`] should be automatically called after the image is loaded
(defaults to `true`). Automatic rotation is also skipped when the loader's own
`:autorotate` option is given.

```rb
ImageProcessing::Vips
  .loader(autorot: false) # disable automatic rotation
  # ...
```

If you would like to have more control over loading, you can load the image
directly using `Vips::Image`, and just pass the `Vips::Image` object as the
source file.

```rb
vips_image = Vips::Image.magickload(file.path, n: -1)

ImageProcessing::Vips
  .source(vips_image)
  # ...
```

#### `#saver`

Specifies options that will be forwarded to [`Vips::Image#write_to_file`].

```rb
ImageProcessing::Vips
  .saver(quality: 100) # alias for :Q
  # ...
```

To strip metadata, use the `:keep` saver option (libvips 8.15+), which can also
keep selected metadata, or `strip: true` on older libvips versions:

```rb
ImageProcessing::Vips
  .saver(keep: :none) # strip all metadata
  .saver(keep: :icc)  # keep only the ICC profile
  # ...
```

To abort saving that takes too long, use the `:timeout` saver option (see
[Large and slow images](#large-and-slow-images)):

```rb
ImageProcessing::Vips
  .saver(timeout: 10) # seconds
  # ...
```

If the `#saver` clause is repeated multiple times, the options are merged.

```rb
ImageProcessing::Vips
  .saver(tile: true)
  .saver(compression: :lzw)

# resolves to

ImageProcessing::Vips
  .saver(tile: true, compression: :lzw)
```

See [`vips_jpegsave()`], [`vips_pngsave()`] etc. for more details on
format-specific save options. Any provided options that are not defined for a
specific saver will be ignored.

By default, libvips will select the appropriate saver based on the file
extension of the destination path. If libvips fails to understand the file
extension, you can force a specific saver:

```rb
ImageProcessing::Vips
  .saver(saver: :tiff) # calls `Vips::Image#tiffsave`
  # ...
```

When a specific saver is forced, options are passed to it as is, without
filtering out unknown ones.

If you would like to have more control over saving, you can call `#call(save:
false)` to get the `Vips::Image` object, and call the saver on it directly.

```rb
vips_image = ImageProcessing::Vips
  .resize_to_limit(400, 400)
  .call(save: false)

vips_image #=> #<Vips::Image ...>

vips_image.write_to_file("/path/to/destination", **options)
```

#### `#apply`

This is a convenience method for sending multiple commands to the builder using
a hash. Hash keys can be any method that the builder responds to. Hash values
can be either a single argument, an array of arguments, or `true`/`nil`
indicating no arguments. Instead of a hash you can also use an array if you
want to send multiple commands with the same name.

```rb
ImageProcessing::Vips
  .apply(
    invert: true,
    smartcrop: [200, 200],
    resize_to_limit: [400, 400],
    convert: "jpg",
    saver: { quality: 100 },
    loader: { shrink: 1.5 }
  )
  # ...
```

## Sharpening

With `#resize_*` operators, you can additionally sharpen the thumbnails via the
`:sharpen` option (sharpening is disabled by default):

```rb
ImageProcessing::Vips
  .source(image)
  .resize_to_limit!(400, 400, sharpen: true)
```

This will use the following [convolution mask] by default:

```rb
Vips::Image.new_from_array [
  [-1, -1, -1],
  [-1, 32, -1],
  [-1, -1, -1]], 24
```

You can also assign your own convolution mask:

```rb
sharpen_mask = Vips::Image.new_from_array [
  [-1, -1, -1],
  [-1, 24, -1],
  [-1, -1, -1]], 16

ImageProcessing::Vips
  .source(image)
  .resize_to_limit!(400, 400, sharpen: sharpen_mask)
```

[ruby-vips]: https://github.com/libvips/ruby-vips
[libvips]: https://www.libvips.org/
[installation instructions]: https://www.libvips.org/install.html
[`Vips::Image`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image
[`Vips::Image.new_from_file`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#new_from_file-class_method
[`Vips::Image#write_to_file`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#write_to_file-instance_method
[`Vips::Image#thumbnail_image`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#thumbnail_image-instance_method
[`Vips::Image#gravity`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#gravity-instance_method
[`Vips::Image#composite`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#composite-instance_method
[`Vips::Image#similarity`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#similarity-instance_method
[`vips_find_trim()`]: https://www.libvips.org/API/current/method.Image.find_trim.html
[`vips_thumbnail()`]: https://www.libvips.org/API/current/ctor.Image.thumbnail.html
[`vips_gravity()`]: https://www.libvips.org/API/current/method.Image.gravity.html
[`vips_composite()`]: https://www.libvips.org/API/current/type_func.Image.composite.html
[`vips_autorot()`]: https://www.libvips.org/API/current/method.Image.autorot.html
[`vips_similarity()`]: https://www.libvips.org/API/current/method.Image.similarity.html
[`vips_jpegload()`]: https://www.libvips.org/API/current/ctor.Image.jpegload.html
[`vips_pngload()`]: https://www.libvips.org/API/current/ctor.Image.pngload.html
[`vips_jpegsave()`]: https://www.libvips.org/API/current/method.Image.jpegsave.html
[`vips_pngsave()`]: https://www.libvips.org/API/current/method.Image.pngsave.html
[direction]: https://www.libvips.org/API/current/enum.CompassDirection.html
[blend mode]: https://www.libvips.org/API/current/enum.BlendMode.html
[convolution mask]: https://en.wikipedia.org/wiki/Kernel_(image_processing)
[watermark]: https://en.wikipedia.org/wiki/Watermark
[crop high low]: https://github.com/janko/image_processing/wiki/Resize-To-Fill
[block untrusted]: https://www.rubydoc.info/gems/ruby-vips/Vips#block_untrusted-class_method
[`Vips::Image.thumbnail`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#thumbnail-class_method
[`Vips::Image.thumbnail_source`]: https://www.rubydoc.info/gems/ruby-vips/Vips/Image#thumbnail_source-class_method
[resize-on-load]: #resize-on-load
