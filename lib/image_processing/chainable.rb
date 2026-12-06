module ImageProcessing
  # Implements a chainable interface for building processing options.
  module Chainable
    # Specify the source image file.
    def source(file)
      branch source: file
    end

    # Specify the output format.
    def convert(format)
      branch(format:)
    end

    # Specify processor options applied when loading the image.
    def loader(**options)
      branch loader: options
    end

    # Specify processor options applied when saving the image.
    def saver(**options)
      branch saver: options
    end

    # Register instrumentation block that will be called around the pipeline.
    def instrumenter(&block)
      branch instrumenter: block
    end

    # Add multiple operations as a hash or an array.
    #
    #   .apply(resize_to_limit: [400, 400], strip: true)
    #   # or
    #   .apply([[:resize_to_limit, [400, 400]], [:strip, true])
    def apply(operations)
      operations.inject(self) do |builder, (name, argument)|
        if builder.send(:invalid_operation?, name)
          fail ArgumentError, "#{name.inspect} is not a valid ImageProcessing operation"
        end

        result =
          if argument == true || argument == nil
            builder.public_send(name)
          elsif argument.is_a?(Array)
            builder.public_send(name, *argument)
          elsif argument.is_a?(Hash)
            builder.public_send(name, **argument)
          else
            builder.public_send(name, argument)
          end

        unless result.is_a?(Chainable)
          fail ArgumentError, "#{name.inspect} is not a valid ImageProcessing operation"
        end

        result
      end
    end

    # Add an operation defined by the processor.
    def operation(name, *args, &block)
      branch operations: [[name, args, *block]]
    end

    # Call the defined processing and get the result. Allows specifying
    # the source file and destination.
    def call(file = nil, destination: nil, **)
      options = {}
      options[:source] = file if file
      options[:destination] = destination if destination

      branch(**options).call!(**)
    end

    # Creates a new builder object, merging current options with new options.
    def branch(**new_options)
      if self.is_a?(Builder)
        options = self.options
      else
        options = DEFAULT_OPTIONS.merge(processor: self::Processor)
      end

      options = options.merge(new_options) do |key, old_value, new_value|
        case key
        when :loader, :saver then old_value.merge(new_value)
        when :operations     then old_value + new_value
        else                      new_value
        end
      end

      Builder.new(options.freeze)
    end

    private

    # Operation names may come from user input, so only allow Chainable's own
    # builder methods and unknown names (which become processor operations via
    # #method_missing). This prevents dispatching to methods such as
    # `Kernel#send`, `BasicObject#instance_eval` or ActiveSupport's
    # `Object#try`, which would allow remote code execution. The processor
    # enforces the same guard when operations are dispatched, which also covers
    # paths that bypass this early check (e.g. the #operation meta-builder).
    #
    # Bang names are rejected here because they are Chainable's execution
    # shortcut (see #method_missing), not operations to chain. #branch,
    # #call and #source are rejected because they would let input overwrite
    # internal builder options, the destination path or the source path.
    def invalid_operation?(name)
      name.end_with?("!") ||
        NON_OPERATION_METHODS.include?(name.to_s) ||
        !ImageProcessing.allowed_method?(self, name, [Chainable])
    end

    # Chainable methods that must not be reachable through #apply.
    NON_OPERATION_METHODS = %w[branch call source].freeze

    # Assume that any unknown method names an operation supported by the
    # processor. Add a bang ("!") if you want processing to be performed.
    def method_missing(name, ...)
      return super if name.end_with?("?")
      return public_send(name.to_s.chomp("!"), ...).call if name.end_with?("!")

      operation(name, ...)
    end

    # Empty options which the builder starts with.
    DEFAULT_OPTIONS = {
      source:     nil,
      loader:     {},
      saver:      {},
      format:     nil,
      operations: [],
      processor:  nil,
    }.freeze
  end
end
