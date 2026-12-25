# frozen_string_literal: true
# shareable_constant_value: experimental_everything

require "strscan"

module SuperSlim
  class Compiler
    include AST

    VOID_ELEMENTS = %w[area base br col embed hr img input keygen link menuitem meta param source track wbr].to_h { [_1, true] }.freeze
    HYPHENATED_ATTRIBUTES = %w[data aria].freeze
    MAX_SCANNED_ATTRIBUTES = 8
    MAX_CLASS_SUFFIX_BYTES = 256
    CONDITIONAL_CLASS = /\A\((["'])([a-zA-Z0-9_ :.-]+)\1 (if|unless) (@?\w+(?:\.\w+)*[?!]?(?:\[:\w+\]|\(\w+\))?)\)\z/
    DOCTYPES = {
      html: {
        "5" => "<!DOCTYPE html>",
        "html" => "<!DOCTYPE html>",
        "strict" => '<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">',
        "frameset" => '<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01 Frameset//EN" "http://www.w3.org/TR/html4/frameset.dtd">',
        "transitional" => '<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN" "http://www.w3.org/TR/html4/loose.dtd">'
      },
      xml: {
        "1.1" => '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">',
        "5" => "<!DOCTYPE html>",
        "html" => "<!DOCTYPE html>",
        "strict" => '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">',
        "frameset" => '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Frameset//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-frameset.dtd">',
        "mobile" => '<!DOCTYPE html PUBLIC "-//WAPFORUM//DTD XHTML Mobile 1.2//EN" "http://www.openmobilealliance.org/tech/DTD/xhtml-mobile12.dtd">',
        "basic" => '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML Basic 1.1//EN" "http://www.w3.org/TR/xhtml-basic/xhtml-basic11.dtd">',
        "transitional" => '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">',
        "svg" => '<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">'
      }
    }.freeze

    BLOCK_SELF_OPENING = /(\A(if|unless|else|elsif|when|in|begin|rescue|ensure|case)\b)|\bdo\s*(\|[^|]*\|\s*)?\z/
    BLOCK_OPENING = /\A(if|begin|unless|else|elsif|when|in|rescue|ensure)\b|\bdo\s*(\|[^|]*\|)?\s*$/
    BLOCK_CONTINUATION = /\A(else|elsif|when|in|rescue|ensure)\b/
    EXPLICIT_END = /\Aend\b/
    CAPTURED_OUTPUT = /\A(if|unless)\b|\bdo\s*(\|[^|]*\|)?\s*$/

    ESCAPED_INTERPOLATION = /\A\\#\{/
    INTERPOLATION_START = /#\{/
    OPENING_BRACE = "{".ord
    CLOSING_BRACE = "}".ord
    UNESCAPED_INTERPOLATION_CODE = /\A\{.*\}\Z/
    INTERPOLATION_FREE_TEXT = /\A([#\\]?[^#\\]*([#\\][^\\#\{][^#\\]*)*)/ # rubocop:disable Style/RedundantRegexpEscape -- `#{` would open an interpolation

    def initialize(format: :html, rails: false, html_safe: String.method_defined?(:html_safe?), preamble: nil, postamble: nil)
      raise ArgumentError, "Invalid format #{format.inspect}" unless DOCTYPES.key?(format)

      @xml = format == :xml
      @doctypes = DOCTYPES.fetch(format)
      @rails = rails
      @html_safe = html_safe ? true : false
      @escape_function = html_safe ? "::SuperSlim::Runtime.escape_html_safe" : "::ERB::Escape.html_escape"
      @preamble = preamble
      @postamble = postamble
    end

    def call(nodes)
      @code = +""
      @static = +""
      @conditional_class = nil
      @variable_count = 0
      @buffer = @rails ? OutputBuffer.new : StringBuffer.new("_buf", @escape_function)

      emit_code(@buffer.open)
      emit_static(@preamble) if @preamble
      compile_children(nodes)
      emit_static(@postamble) if @postamble
      emit_code(@buffer.close)
      @code
    end

    # Byte offset of each `{` to that of the `}` closing it, in one pass: a regexp of balanced braces backtracks
    # exponentially, and rescans the rest of the text from each `#{` left open.
    def self.closing_braces(text)
      closing_by_opening = {}
      openings = []
      text.each_byte.with_index do |byte, index|
        if byte == OPENING_BRACE
          openings << index
        elsif byte == CLOSING_BRACE && (opening = openings.pop)
          closing_by_opening[opening] = index
        end
      end
      closing_by_opening
    end

    # The text cut at its interpolations, as [:static, text] and [:dynamic, code, escape] parts: `#{{code}}` is not
    # escaped, and its code comes without the inner braces.
    def self.interpolation_parts(text)
      return [[:static, text]] unless text.include?('#{')

      closing_by_opening = closing_braces(text)
      scanner = StringScanner.new(text)
      parts = []
      until scanner.eos?
        if scanner.skip(ESCAPED_INTERPOLATION)
          parts << [:static, '#{']
        elsif scanner.match?(INTERPOLATION_START) && (closing = closing_by_opening[scanner.pos + 1])
          code = text.byteslice(scanner.pos + 2...closing)
          scanner.pos = closing + 1
          escape = !code.match?(UNESCAPED_INTERPOLATION_CODE)
          parts << [:dynamic, escape ? code : code[1..-2], escape]
        else
          parts << [:static, scanner.scan(INTERPOLATION_FREE_TEXT)]
        end
      end
      parts
    end

    # The line breaks inside the text's interpolations, which its compiled code keeps.
    def self.interpolation_newlines(text)
      return 0 unless text.include?("\n") && text.include?('#{')

      interpolation_parts(text).sum { |kind, code| (kind == :dynamic) ? code.count("\n") : 0 }
    end

    private

    def compile_children(nodes)
      block_open = false
      nodes.each do |node|
        if node.is_a?(Control)
          compile_error!("Explicit end statements are forbidden") if node.code.match?(EXPLICIT_END)

          emit_code("end") if block_open && !node.code.match?(BLOCK_CONTINUATION)
          block_open = with_do(node.code, node.children).match?(BLOCK_OPENING)
        elsif block_open && node != NEWLINE
          emit_code("end")
          block_open = false
        end
        compile_node(node)
      end
      emit_code("end") if block_open
    end

    def compile_node(node)
      case node
      when NEWLINE
        @code << "\n" unless @newline_emitted
        @newline_emitted = false
      when Static then emit_static(node.text)
      when Text then emit_interpolated(node.text)
      when TextBlock then compile_children(node.children)
      when Tag then compile_tag(node)
      when Control then compile_control(node)
      when Output then compile_output(node)
      when InlineHtml
        emit_interpolated(node.text)
        compile_children(node.children)
      when Comment
        emit_static("<!--")
        compile_children(node.children)
        emit_static("-->")
      when Doctype then emit_static(doctype(node.type))
      when Embedded then compile_embedded(node)
      end
    end

    def compile_control(control)
      emit_code(with_do(control.code, control.children))
      compile_children(control.children)
    end

    def compile_output(output)
      code = with_do(output.code, output.children)
      unless code.match?(CAPTURED_OUTPUT)
        emit_output(code, output.escape)
        return compile_children(output.children)
      end

      returned_value = new_variable
      emit_code("#{returned_value} = #{code}")
      if @rails
        compile_children(output.children)
      else
        # The block returns what its children render.
        captured = new_variable
        capture_into(captured) { compile_children(output.children) }
        emit_code(captured)
      end
      emit_code("end")
      emit_output(returned_value, output.escape)
    end

    def with_do(code, children)
      code = without_trailing_comment(code)
      (code.match?(BLOCK_SELF_OPENING) || AST.empty?(children)) ? code : "#{code} do"
    end

    # A comment that ends the code would swallow what the compiler writes after it, such as the closing
    # parenthesis of an output or the `do` of a block. It never runs, so it is left out. One alone on a line
    # stays: a backslash before it carries the code on to that line.
    def without_trailing_comment(code)
      comment_offset = Parser::RubyBrackets.code_comment_offset(code) or return code

      code.byteslice(0, comment_offset).sub(/[ \t]+\z/, "")
    end

    def compile_tag(tag)
      return compile_dynamic_tag(tag) if tag.name == "*"

      closed = tag.content.nil? || (AST.renders_nothing?(tag.content) && (@xml || VOID_ELEMENTS.key?(tag.name)))
      @static << "<" << tag.name
      compile_attributes(tag.attributes)
      emit_static((closed && @xml) ? " />" : ">")
      return if closed && tag.content.nil?

      compile_children(tag.content)
      @static << "</" << tag.name << ">" unless closed
    end

    def compile_dynamic_tag(tag)
      attributes = compile_runtime_attributes(tag.attributes)
      if tag.content.nil?
        emit_output("#{attributes}.build_tag", false)
      elsif AST.empty?(tag.content)
        emit_output(%(#{attributes}.build_tag("")), false)
        compile_children(tag.content)
      else
        content = new_variable
        capture_into(content) { compile_children(tag.content) }
        emit_output("#{attributes}.build_tag(#{content})", false)
      end
    end

    def compile_attributes(attributes)
      return if attributes.empty?
      return emit_output(compile_runtime_attributes(attributes), false) if attributes.any? { runtime_attribute?(_1) }

      # A tag has a handful of attributes: scanning them again costs less than a hash of their names, which only a
      # long list needs, as the scans grow with its square.
      seen_names = {} if attributes.size > MAX_SCANNED_ATTRIBUTES
      attributes.each_with_index do |attribute, index|
        name = attribute.name
        next if name == "class"

        if seen_names
          next seen_names[name] = true unless seen_names.key?(name)
        elsif attributes.index { _1.name == name } == index
          next
        end

        # Reported on the last line of the attributes, like the tag's compiled code, which follows their code.
        lines_ahead = attributes.sum { |other| code_newlines(other) }
        compile_error!("Multiple #{name} attributes specified", lines_ahead:)
      end

      # Every class value renders at the place of the first class attribute.
      classes_compiled = false
      attributes.each do |attribute|
        next compile_attribute(attribute) unless attribute.name == "class"
        next if classes_compiled

        classes_compiled = true
        if attributes.all? { _1.name != "class" || _1.is_a?(StaticAttribute) }
          compile_static_classes(attributes)
        else
          next if compile_conditional_class(attributes)

          compile_class_attribute(attributes.filter_map { attribute_parts(_1) if _1.name == "class" })
        end
      end
    end

    # Shortcuts, the most common classes: their values join at compile time.
    def compile_static_classes(attributes)
      opened = false
      attributes.each do |attribute|
        next if attribute.name != "class" || attribute.value.empty?

        @static << (opened ? " " : ' class="') << attribute.value
        opened = true
      end
      @static << '"' if opened
    end

    # Keep the opening tag before the predicate, which may write to the buffer or raise.
    # Restrict the literal to class names that need neither Ruby nor HTML escaping.
    def compile_conditional_class(attributes)
      last = attributes.rindex { _1.name == "class" }
      attribute = attributes[last]
      return unless attribute.is_a?(CodeAttribute) && (match = CONDITIONAL_CLASS.match(attribute.code))

      shortcuts = attributes[0...last].select { _1.name == "class" }
      return unless shortcuts.all?(StaticAttribute)

      prefix = shortcuts.filter_map { _1.value unless _1.value.empty? }.join(" ")
      _, literal, keyword, predicate = match.captures
      enabled = prefix.empty? ? literal : "#{prefix} #{literal}"
      condition = new_variable
      emit_code("#{condition} = (true #{keyword} #{predicate})")
      @conditional_class = [condition, %( class="#{enabled}"), prefix.empty? ? +"" : %( class="#{prefix}")]
      true
    end

    def runtime_attribute?(attribute)
      attribute.is_a?(Splat) || (attribute.is_a?(CodeAttribute) && HYPHENATED_ATTRIBUTES.include?(attribute.name))
    end

    def compile_attribute(attribute)
      case attribute
      when BooleanAttribute then emit_boolean_attribute(attribute.name)
      when CodeAttribute then compile_code_attribute(attribute)
      when StaticAttribute then @static << " " << attribute.name << '="' << attribute.value << '"'
      else emit_attribute(attribute.name, attribute_parts(attribute))
      end
    end

    def compile_code_attribute(attribute)
      case attribute.code
      when "true" then emit_boolean_attribute(attribute.name)
      when "false", "nil" then nil
      else
        value = new_variable
        # A case on literals compiles to a jump table: no `==` call for the strings and numbers most values are.
        emit_code("case (#{value} = #{attribute.code})")
        emit_code("when true")
        emit_boolean_attribute(attribute.name)
        emit_code("when false, nil")
        emit_code("else")
        emit_attribute(attribute.name, [[:dynamic, value, attribute.escape]])
        emit_code("end")
      end
    end

    # Slim joins the non-empty values with spaces and drops an empty result. When the first value carries literal
    # text, as shortcuts always come first, the attribute is certain to render: each later value only needs its
    # separator, so nothing is joined at render time.
    def compile_class_attribute(values)
      values = values.reject { |parts| parts.all? { |kind, value| kind == :static && value.empty? } }
      return if values.empty?

      if literal_text?(values.first)
        emit_static(' class="')
        values.each_with_index { |parts, index| emit_class_value(parts, separator: index > 0) }
        emit_static('"')
      else
        classes = new_variable
        expressions = values.map { string_expression(_1) }
        emit_code((values.size == 1) ? "#{classes} = #{expressions.first}" : "#{classes} = ::SuperSlim::Runtime.join_classes(#{expressions.join(", ")})")
        emit_code("unless #{classes}.empty?")
        emit_attribute("class", [[:raw, classes]])
        emit_code("end")
      end
    end

    def emit_class_value(parts, separator:)
      if literal_text?(parts)
        emit_static(" ") if separator
        emit_parts(parts)
      else
        value = new_variable
        emit_code("#{value} = #{string_expression(parts)}")
        emit_code("unless #{value}.empty?")
        emit_static(" ") if separator
        emit_output(value, false)
        emit_code("end")
      end
    end

    def literal_text?(parts)
      parts.any? { |kind, value| kind == :static && !value.empty? }
    end

    def compile_runtime_attributes(attributes)
      builder = new_variable
      emit_code("#{builder} = ::SuperSlim::Runtime::#{@html_safe ? "HtmlSafeAttributes" : "Attributes"}.new")
      attributes.each do |attribute|
        case attribute
        when Splat
          emit_code("#{builder}.splat_attrs((#{attribute.code}))")
        when CodeAttribute
          emit_code("#{builder}.code_attr(#{frozen_literal(attribute.name)}, #{attribute.escape}, (#{attribute.code})#{unchecked_name(attribute.name)})")
        else
          emit_code("#{builder}.attr(#{frozen_literal(attribute.name)}, #{string_expression(attribute_parts(attribute))}#{unchecked_name(attribute.name)})")
        end
      end
      builder
    end

    def attribute_parts(attribute)
      case attribute
      when StaticAttribute then [[:static, attribute.value]]
      when BooleanAttribute then []
      when CodeAttribute
        value = new_variable
        emit_code("#{value} = #{attribute.code}")
        [[:raw, "::SuperSlim::Runtime.class_value(#{value}, #{attribute.escape}, #{@html_safe})"]]
      when QuotedAttribute
        Compiler.interpolation_parts(attribute.text).map do |kind, value, escape|
          (kind == :static && attribute.escape) ? [:static, ERB::Escape.html_escape(value)] : [kind, value, escape]
        end
      end
    end

    def emit_attribute(name, parts)
      @static << " " << name << '="'
      emit_parts(parts)
      @static << '"'
    end

    def emit_boolean_attribute(name)
      @static << " " << name
      @static << '=""' if @xml
    end

    def emit_parts(parts)
      parts.each do |kind, value, escape|
        case kind
        when :static then emit_static(value)
        when :dynamic then emit_output(value, escape)
        when :raw then emit_output(value, false)
        end
      end
    end

    def string_expression(parts)
      if parts.size == 1
        kind, value, escape = parts.first
        return "#{@escape_function}((#{value}))" if kind == :dynamic && escape
        return value if kind == :raw
      end
      return frozen_literal(parts.map { _1[1] }.join) if parts.all? { _1[0] == :static }

      literal = parts.map do |kind, value, escape|
        case kind
        when :static then value.inspect[1..-2]
        when :dynamic then escape ? "\#{#{@escape_function}((#{value}))}" : "\#{#{value}}"
        when :raw then "\#{#{value}}"
        end
      end
      %("#{literal.join}")
    end

    # A name found valid now needs no check at render time; the parser lets through some the runtime refuses, such
    # as control characters, which still raise when they render.
    def unchecked_name(name)
      ", false" unless name.match?(Runtime::Attributes::INVALID_NAME)
    end

    # Rails compiles templates without `frozen_string_literal`: a bare literal would allocate on every render.
    def frozen_literal(text)
      "#{text.inspect}.freeze"
    end

    def emit_interpolated(text)
      text.include?('#{') ? emit_parts(Compiler.interpolation_parts(text)) : emit_static(text)
    end

    def compile_embedded(embedded)
      case embedded.engine
      when "ruby", "markdown"
        # Their attributes are dropped, and with them the lines their interpolations go on to.
        @code << ("\n" * embedded.attributes.sum { code_newlines(_1) })
      end
      case embedded.engine
      when "ruby" then compile_ruby(embedded.children)
      when "javascript" then compile_tag(Tag.new("script", embedded.attributes, [TextBlock.new(embedded.children)]))
      when "css" then compile_tag(Tag.new("style", embedded.attributes, embedded.children))
      when "markdown" then compile_markdown(embedded.children)
      end
    end

    # Keeps every line of the block on its template line, blank lines included. The code must end with a
    # newline, as its last line may be a comment: when no blank line follows, that newline is the one of the
    # newline node that comes next. Code on the `ruby:` line itself has no newline before it, an empty block none
    # at all.
    def compile_ruby(children)
      code = children.grep(Text).map(&:text).join
      leading_newline_count = children.index { _1 != NEWLINE } || children.size
      trailing_newline_count = children.count(NEWLINE) - leading_newline_count - code.count("\n")
      @code << ("\n" * leading_newline_count)
      return if code.empty?

      emit_code(code)
      @code << ("\n" * [trailing_newline_count, 1].max)
      @newline_emitted = trailing_newline_count.zero?
    end

    def compile_markdown(children)
      require "markly"

      placeholder = "%#{object_id.abs.to_s(36)}%"
      dynamic_parts = []
      markdown = children.grep(Text).flat_map { Compiler.interpolation_parts(_1.text) }.map do |part|
        next part[1] if part.first == :static

        dynamic_parts << part
        "#{placeholder}#{dynamic_parts.size - 1}%"
      end
      Markly.render_html(markdown.join).split(/#{placeholder}(\d+)%/).each_with_index do |piece, index|
        index.odd? ? emit_parts([dynamic_parts[piece.to_i]]) : emit_static(piece)
      end
      children.count(NEWLINE).times { @code << "\n" }
    rescue LoadError
      raise Error, "Embedded engine markdown requires the markly gem"
    end

    def doctype(type)
      type = type.downcase
      if (xml = type.match(/\Axml(\s+(.+))?\z/))
        compile_error!("Invalid xml directive in html mode") unless @xml

        %(<?xml version="1.0" encoding="#{xml[2] || "utf-8"}" ?>)
      else
        @doctypes[type] || compile_error!("Invalid doctype #{type}")
      end
    end

    # The lines an attribute's Ruby code goes on to: a code attribute's, and those of a quoted attribute's
    # interpolations, which the parser leaves to the code.
    def code_newlines(attribute)
      case attribute
      when CodeAttribute then attribute.code.count("\n")
      when QuotedAttribute then Compiler.interpolation_newlines(attribute.text)
      else 0
      end
    end

    # The compiled code keeps each template line on its own line, so the newlines written so far give the line of
    # the node being compiled: no node carries its line, which would cost every template line. Code not written
    # yet may still hold `lines_ahead` of them.
    def compile_error!(message, lines_ahead: 0)
      raise CompileError.new(message, @code.count("\n") + lines_ahead + 1)
    end

    def capture_into(variable)
      if @rails
        emit_code("#{variable} = capture do")
        yield
        emit_code("end")
      else
        outer_buffer = @buffer
        flush_static
        @buffer = StringBuffer.new(variable, @escape_function)
        emit_code(@buffer.open)
        yield
        flush_static
        @buffer = outer_buffer
      end
    end

    def emit_static(text)
      @static << text
    end

    # The buffers write their statements straight into the compiled code: no string for each one.
    def emit_output(code, escape)
      flush_static
      separate_statement
      escape ? @buffer.escaped(@code, code) : @buffer.raw(@code, code)
    end

    def emit_code(code)
      flush_static
      separate_statement
      @code << code
    end

    def flush_static
      if @conditional_class
        condition, enabled, disabled = @conditional_class
        @conditional_class = nil
        # Bound the amount of neighbouring markup duplicated in the generated Ruby.
        if @static.bytesize <= MAX_CLASS_SUFFIX_BYTES
          enabled << @static
          disabled << @static
          @static.clear
        end
        separate_statement
        if disabled.empty?
          @buffer.static(@code, enabled)
          @code << " if " << condition
        else
          @buffer.raw(@code, "#{condition} ? #{frozen_literal(enabled)} : #{frozen_literal(disabled)}")
        end
      end
      return if @static.empty?

      separate_statement
      @buffer.static(@code, @static)
      @static.clear
    end

    def separate_statement
      @code << "; " unless @code.empty? || @code.end_with?("\n")
    end

    def new_variable
      "_super_slim#{@variable_count += 1}"
    end

    class StringBuffer
      def initialize(name, escape_function)
        @name = name
        @escape_function = escape_function
      end

      def open = "#{@name} = +\"\""
      def close = @name

      def static(code, text)
        code << @name << " << " << text.inspect << ".freeze"
      end

      def escaped(code, ruby)
        code << @name << " << " << @escape_function << "((" << ruby << "))"
      end

      def raw(code, ruby)
        code << @name << " << (" << ruby << ").to_s"
      end
    end

    class OutputBuffer
      def open = "@output_buffer = output_buffer || ActionView::OutputBuffer.new"
      def close = "@output_buffer"

      def static(code, text)
        code << "@output_buffer.safe_concat(" << text.inspect << ".freeze)"
      end

      def escaped(code, ruby)
        code << "@output_buffer << (" << ruby << ")"
      end

      def raw(code, ruby)
        code << "@output_buffer.safe_concat((" << ruby << ").to_s)"
      end
    end
  end
end
