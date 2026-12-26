# frozen_string_literal: true

require "lint_roller"
require "strscan"
require_relative "../super_slim"
require_relative "linter"

module SuperSlim
  # Loaded by RuboCop from `plugins: [super_slim]`: lints the Ruby of each template, offenses at their place in the `.slim` file.
  module RuboCop
    class Plugin < LintRoller::Plugin
      def about
        LintRoller::About.new(name: "super_slim", version: VERSION, homepage: "https://github.com/levups/super-slim",
          description: "Lints the Ruby of Slim templates, read by SuperSlim's parser")
      end

      def supported?(context)
        context.engine == :rubocop
      end

      def rules(_context)
        ::RuboCop::Runner.ruby_extractors.unshift(RubyExtractor)
        LintRoller::Rules.new(type: :path, config_format: :rubocop, value: File.expand_path("../../config/rubocop.yml", __dir__))
      end
    end

    # Hands RuboCop each piece of Ruby with its offset: a piece is a slice of the template, so autocorrection
    # writes back into the template.
    class RubyExtractor
      Fragment = Struct.new(:code, :offset)

      # Slim reads a control line as the head of a block: its keyword and `do` belong to the indented lines.
      LEADING_KEYWORD = /\A(?:begin|case|else|elsif|ensure|if|rescue|unless|until|when|while|for[ \t]+\w+[ \t]+in)\b[ \t]*/
      TRAILING_DO = /(?:\b[ \t]*|[ \t])do[ \t]*(\|[^|]*\|)?[ \t]*(#.*)?\z/
      WHEN = /\A\s*when[ \t]/
      THEN = /[ \t]then(?:[ \t].*)?\z/m
      INTERPOLATION_START = /#\{/
      ESCAPED_INTERPOLATION = /\\#\{/
      UNESCAPED_INTERPOLATION_CODE = /\A\{.*\}\z/m
      TEXT_WITHOUT_INTERPOLATION = /[^#\\]+|./m
      ENGINE_COLON = /:[ \t]*\z/

      def self.call(processed_source)
        new(processed_source).call if processed_source.path&.end_with?(".slim")
      end

      def initialize(processed_source)
        @processed_source = processed_source
        # Offsets count in the source buffer, which reads \r\n as \n: counted with the \r, a correction lands one
        # character further for each line above it.
        @source = processed_source.raw_source.gsub("\r\n", "\n")
      end

      def call
        fragments.filter_map do |fragment|
          next if fragment.code.strip.empty?

          {offset: fragment.offset, processed_source: processed_source_of(fragment.code)}
        end
      end

      private

      def fragments
        parser = Parser.new(file: @processed_source.path, outline: true, tailwind_classes: tailwind_classes?)
        parser.call(@source)
        @byte = @character = 0
        parser.ruby_ranges.flat_map do |kind, first, last|
          # From the start of its first line, so that the indentation of a `ruby:` block is the same on every line,
          # unless the code starts on the line of `ruby:` itself.
          if kind == :embedded_ruby
            # byterindex must start at a character boundary, even for an incomplete template.
            line_start = (@source.byterindex("\n", byte_offset(first - 1)) || -1) + 1
            line_head = @source.byteslice(line_start...byte_offset(first))
            inline = line_head.match?(ENGINE_COLON)
            first -= line_head.size unless inline
          end
          fragment = Fragment.new(@source.byteslice(byte_offset(first)...byte_offset(last)), first)
          case kind
          when :text then interpolations(fragment)
          when :code then quote_after_equals?(fragment) ? [] : without_block_syntax(fragment)
          when :embedded_ruby then (inline && !first_line_independent?(fragment.code)) ? [] : [fragment]
          end
        end
      rescue SyntaxError
        []
      end

      # `h1 ="Posts"` corrected to `h1 ='Posts'` would start with `='`, Slim's marker for a trailing space, which can
      # also follow `<` and `>`.
      def quote_after_equals?(fragment)
        fragment.code.match?(/\A["%?]/) && "=<>".include?(@source.getbyte(byte_offset(fragment.offset) - 1).chr)
      end

      # RuboCop reads the code after `ruby:` as if it started at column 0: it would align the end of a heredoc or
      # the `rescue` of a `begin` opened there with that column, out of the block.
      def first_line_independent?(code)
        # With its line break: without it, the parser gem reads `puts <<~SQL` as `puts << ~SQL`.
        code.split(/(?<=\n)/, 2).all? { processed_source_of(_1).valid_syntax? }
      end

      # A `ruby:` block starts at the beginning of its first line, so the cursor also moves back.
      def byte_offset(character_offset)
        return character_offset if @source.ascii_only?

        while @character > character_offset
          @byte -= 1
          @character -= 1 unless (@source.getbyte(@byte) & 0xc0) == 0x80
        end
        return @byte if @character == character_offset

        count = character_offset - @character
        # At most 4 bytes per character: a slice up to the end of the template would be scanned whole at each call.
        @byte += @source.byteslice(@byte, count * 4)[0, count].bytesize
        @character = character_offset
        @byte
      end

      # A broken configuration is `super-slim lint`'s to report: here it would stop RuboCop on every template.
      def tailwind_classes?
        configuration = Linter.configuration
        configuration.key?("tailwind_classes") ? configuration["tailwind_classes"] : SuperSlim.tailwind_classes
      rescue Error, SystemCallError
        SuperSlim.tailwind_classes
      end

      def interpolations(text)
        return [] unless text.code.include?('#{')

        closing_by_opening = Compiler.closing_braces(text.code)
        scanner = StringScanner.new(text.code)
        fragments = []
        until scanner.eos?
          next if scanner.skip(ESCAPED_INTERPOLATION)

          if scanner.match?(INTERPOLATION_START) && (closing = closing_by_opening[scanner.pos + 1])
            code = text.code.byteslice(scanner.pos + 2...closing)
            scanner.pos = closing + 1
            offset = text.offset + scanner.charpos - code.size - 1
            fragments << (code.match?(UNESCAPED_INTERPOLATION_CODE) ? Fragment.new(code[1..-2], offset + 1) : Fragment.new(code, offset))
          else
            scanner.skip(TEXT_WITHOUT_INTERPOLATION)
          end
        end
        fragments
      end

      def without_block_syntax(fragment)
        whens(fragment).map do |clause|
          keyword = clause.code[LEADING_KEYWORD].to_s
          Fragment.new(clause.code[keyword.size..].sub(TRAILING_DO, ""), clause.offset + keyword.size)
        end
      end

      # `when a, b` holds two expressions, which RuboCop reads as an array: each one becomes a fragment.
      def whens(fragment)
        keyword = fragment.code[WHEN] or return [fragment]
        conditions = fragment.code[keyword.size..].sub(THEN, "")
        array = processed_source_of("[#{conditions}]").ast
        return [fragment] unless array&.array_type?

        array.children.map do |condition|
          Fragment.new(condition.source, fragment.offset + keyword.size + condition.source_range.begin_pos - 1)
        end
      end

      def processed_source_of(code)
        processed_source = ::RuboCop::ProcessedSource.new(code, @processed_source.ruby_version, @processed_source.path,
          parser_engine: @processed_source.parser_engine)
        processed_source.config = @processed_source.config
        processed_source.registry = @processed_source.registry
        processed_source
      end
    end
  end
end
