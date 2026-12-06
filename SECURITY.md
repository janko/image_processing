# Security Policy

## Supported Versions

Security fixes are released for the latest version of the gem only.

## Scope

`#apply`, `#loader` and `#saver` are meant for processing steps defined by the
application (e.g. Active Storage variants). Applications that pass user input
to them should allowlist operation names and validate their arguments.

ImageProcessing does stop operation and option names from reaching Ruby methods
that aren't image operations, such as `Kernel#send`, `#instance_eval` or
builder methods like `#source`. Ways around that are in scope.

The following are out of scope:

* ImageMagick options and libvips operations reachable by name, including ones
  that read or write files (e.g. `-write`, `pngsave`)
* argument values, such as file paths passed to `#composite` or raw arguments
  passed to `#append`
* vulnerabilities in MiniMagick, ruby-vips, ImageMagick or libvips, which should
  be reported to those projects

## Reporting a Vulnerability

Please **do not** report security vulnerabilities through public GitHub issues, discussions, or pull requests.

Instead, report them privately via GitHub's [private vulnerability reporting](https://github.com/janko/image_processing/security/advisories/new) ("Report a vulnerability" button under the repository's **Security** tab).

Please include as much of the following as you can:

* a description of the vulnerability and its impact
* steps to reproduce or a proof of concept
* affected versions
* any suggested fix

You should receive a response within a few days. Once the issue is confirmed, a fix will be prepared and released, and a security advisory will be published crediting you (unless you prefer to remain anonymous).
