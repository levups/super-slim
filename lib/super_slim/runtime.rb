# frozen_string_literal: true

require "erb/escape"

module SuperSlim
  module Runtime
    module_function

    def escape_html(value)
      ERB::Escape.html_escape(value.to_s)
    end

    def escape_html_safe(value)
      string = value.to_s
      (string.html_safe? || value.html_safe?) ? string : ERB::Escape.html_escape(string)
    end

    def class_value(value, escape, html_safe)
      if value.is_a?(Array)
        # `flatten` returns a new array: changing it in place spares one more.
        classes = value.flatten.map!(&:to_s)
        classes.reject!(&:empty?)
        value = classes.join(" ")
      end
      return value.to_s unless escape

      html_safe ? escape_html_safe(value) : escape_html(value)
    end

    def join_classes(*values)
      values.reject!(&:empty?)
      values.join(" ")
    end

    # Attributes only known at render time: splats (`*hash`), `data=`/`aria=` hashes and dynamic tags (`*{tag: "a"}`).
    # A hash of each attribute's rendered value by name, in the order they render: one object per tag.
    class Attributes < Hash
      # Slim lets tabs and line breaks through: they end a name, so `data: {"x\tonclick" => code}` set onclick.
      INVALID_NAME = /[[:cntrl:] "'>\/=]/
      # Read after escaping, which turns markup into entities: `&` is refused with the rest.
      VALID_TAG = /\A[a-zA-Z][^[:cntrl:] "'&<>\/=]*\z/
      HYPHENATED = %w[data aria].freeze
      # Far deeper than any page needs, and short of the stack a hash referring to itself would exhaust.
      MAX_HYPHENATED_DEPTH = 100

      # Names are checked unless the compiler already found them valid: those from render-time data always are.
      def code_attr(name, escape, value, check = true)
        if name == "class"
          value = value.is_a?(Array) ? value.join(" ") : value.to_s
          attr(name, escape(escape, value), false) unless value.empty?
        elsif value.is_a?(Hash) && HYPHENATED.include?(name)
          hyphenated_attr(name, escape, value)
        elsif value
          attr(name, escape(escape, value), check)
        end
      end

      def splat_attrs(splat)
        splat.each { |name, value| code_attr(name.is_a?(Symbol) ? name.name : name.to_s, true, value) }
      end

      def attr(name, value, check = true)
        raise InvalidAttributeNameError, "Invalid attribute name '#{name}' was rendered" if check && (name.empty? || name.match?(INVALID_NAME))

        # As in Slim, a nil or false left by an unescaped hash (`data==`) gives way to a later value.
        if !self[name]
          self[name] = value
        elsif name == "class"
          self[name] = "#{self[name]} #{value}"
        else
          raise "Multiple #{name} attributes specified"
        end
      end

      # Rails' `capture` returns nil for a block that renders nothing: only `false` means a tag written without content.
      def build_tag(content = false)
        tag = delete("tag").to_s
        tag = "div" if tag.empty?
        raise InvalidTagNameError, "Invalid tag name '#{tag}' was rendered" unless tag.match?(VALID_TAG)
        (content == false) ? "<#{tag}#{self} />" : "<#{tag}#{self}>#{content}</#{tag}>"
      end

      def to_s
        html = +""
        each do |name, value|
          html << " " << name
          html << %(=") << value.to_s << %(") unless true.equal?(value)
        end
        html
      end

      private

      def hyphenated_attr(name, escape, value, depth = 0)
        if value.is_a?(Hash)
          raise Error, "A data or aria hash is nested more than #{MAX_HYPHENATED_DEPTH} levels deep" if depth > MAX_HYPHENATED_DEPTH

          value.each { |key, nested_value| hyphenated_attr("#{name}-#{key}", escape, nested_value, depth + 1) }
        else
          attr(name, escape(escape, value))
        end
      end

      # 2026-12: `value == true` leaves YJIT's compiled code when the value is an integer (Ruby 3.3 to 4.1).
      def escape(escape, value)
        (!escape || true.equal?(value)) ? value : Runtime.escape_html(value)
      end
    end

    # Values that are `html_safe?` render as they are.
    class HtmlSafeAttributes < Attributes
      private

      def escape(escape, value)
        (!escape || true.equal?(value)) ? value : Runtime.escape_html_safe(value)
      end
    end
  end
end
