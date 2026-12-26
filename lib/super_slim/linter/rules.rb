# frozen_string_literal: true
# shareable_constant_value: experimental_everything

require "prism"

module SuperSlim
  class Linter
    module Rules
      # In the order of this file, which orders the offenses of one line: Module#constants has no order of its own.
      def self.all
        constants.sort_by { const_source_location(_1).last }.filter_map do |constant_name|
          rule = const_get(constant_name)
          rule if rule < Rule
        end
      end

      class Rule
        DEFAULTS = {enabled: true}.freeze
        GLOB_FLAGS = File::FNM_PATHNAME | File::FNM_EXTGLOB | File::FNM_DOTMATCH
        # 2026-11: for Prism 0.19 (Ruby 3.3), which has no `encoding: false`: each `:` or `=` after `coding` in a comment
        # on the first line, or the second after a shebang, which Prism reads as the source's encoding, even after a
        # byte order mark.
        MAGIC_ENCODING = /(?:\A\uFEFF?(?:[ \t]*#![^\n]*\n)?[ \t]*#|(?!\A)\G)[^\n]*?coding[ \t\v\f\r]*\K[:=]/i
        # 2026-11: tried rather than read from the version: Prism 0.19's FFI backend takes the option and ignores it.
        IGNORES_MAGIC_ENCODING = begin
          Prism.parse("# encoding: us-ascii\nCafé", encoding: false).value.slice.encoding == Encoding::UTF_8
        rescue TypeError
          false
        end

        # Not memoized: a Ractor other than the main one can't set a class's instance variable.
        def self.rule_name
          name.split("::").last
        end

        def initialize(options)
          @options = options
        end

        def applies_to?(path)
          included = options[:include].nil? || Array(options[:include]).any? { File.fnmatch?(_1, path, GLOB_FLAGS) }
          included && (options[:exclude].nil? || Array(options[:exclude]).none? { File.fnmatch?(_1, path, GLOB_FLAGS) })
        end

        private

        attr_reader :options

        def offense(document, lineno, message)
          Offense.new(document.path, lineno, self.class.rule_name, message)
        end

        def each_tag(document, name = nil)
          document.each_tag do |tag, ancestors|
            yield tag, ancestors if name.nil? || tag.name == name
          end
        end

        def attribute_names(tag)
          tag.attributes.filter_map { _1.name unless _1.is_a?(AST::Splat) }
        end

        # Text nodes carry no line of their own: they take the line of the closest node that does.
        def line_near(document, node, ancestors)
          document.line_of(node) || document.line_of(ancestors.located)
        end

        def each_line(document)
          document.lines.each.with_index(1)
        end

        def missing_attribute(document, tag_name, attribute_name, message)
          enum_for(:each_tag, document, tag_name).filter_map do |tag,|
            offense(document, document.line_of(tag), message) unless splat?(tag) || attribute_names(tag).include?(attribute_name)
          end
        end

        JAVASCRIPT_TYPES = ["", "module", "importmap", "text/javascript", "application/javascript"].freeze

        # A `script` without `type`, or of a type browsers run: not a template or JSON data.
        def javascript_type?(tag)
          type = tag.attributes.find { _1.respond_to?(:name) && _1.name == "type" } or return true
          (value = literal_value(type)).nil? || JAVASCRIPT_TYPES.include?(value.strip.downcase)
        end

        def splat?(tag)
          tag.attributes.any? { _1.is_a?(AST::Splat) }
        end

        # The value when it is written literally, nil when it is computed.
        def literal_value(attribute)
          case attribute
          when AST::StaticAttribute then attribute.value
          when AST::QuotedAttribute then attribute.text unless attribute.text.include?('#{')
          end
        end

        def literal_attributes(tag, name)
          tag.attributes.select { _1.respond_to?(:name) && _1.name == name && literal_value(_1) }
        end

        # Each piece of Ruby in the template, with the line it starts on: `-` and `=` lines, attribute values, splats,
        # `ruby:` blocks, and the interpolations of text, inline HTML and quoted attributes.
        def each_ruby(document)
          document.each_node do |node, ancestors|
            case node
            when AST::Control, AST::Output then yield node.code, document.line_of(node)
            when AST::Tag then each_attribute_ruby(node.attributes) { |code| yield code, document.line_of(node) }
            when AST::InlineHtml then each_interpolation(node.text) { |code| yield code, document.line_of(node) }
            when AST::Embedded
              each_attribute_ruby(node.attributes) { |code| yield code, document.line_of(node) }
              yield ruby_block_code(node), document.line_of(node) + 1 if ruby_block?(node)
            when AST::Text
              next if ruby_block?(ancestors.last)

              each_interpolation(node.text) { |code| yield code, line_near(document, node, ancestors) }
            end
          end
        end

        def each_attribute_ruby(attributes, &)
          attributes.each do |attribute|
            case attribute
            when AST::CodeAttribute, AST::Splat then yield attribute.code
            when AST::QuotedAttribute then each_interpolation(attribute.text, &)
            end
          end
        end

        def each_interpolation(text)
          Compiler.interpolation_parts(text).each { |kind, code| yield code if kind == :dynamic }
        end

        def ruby_block?(node)
          node.is_a?(AST::Embedded) && node.engine == "ruby"
        end

        def ruby_block_code(embedded)
          embedded.children.grep(AST::Text).map(&:text).join
        end

        # Prism reads a `- if` or `- each do` line without its `end`, as it reads code with errors: the tree it gives
        # holds the calls written.
        def each_prism_node(code_or_node)
          stack = [code_or_node.is_a?(String) ? prism_as_utf8(:parse, code_or_node).value : code_or_node]
          until stack.empty?
            node = stack.pop
            yield node
            stack.concat(node.compact_child_nodes)
          end
        end

        # `# encoding: us-ascii` on the first line of a `ruby:` block makes Prism read the code in that encoding and
        # split a name like `Café` in two. Slim compiles the block into the template, where Ruby reads it as UTF-8:
        # Prism is told to as well. `method` is `:parse` or `:lex`.
        def prism_as_utf8(method, code)
          return Prism.public_send(method, code, encoding: false) if IGNORES_MAGIC_ENCODING

          # 2026-11: Prism 0.19 (Ruby 3.3) has no `encoding: false`: the comment's `:` is blunted, offsets kept.
          Prism.public_send(method, code.match?(MAGIC_ENCODING) ? code.gsub(MAGIC_ENCODING, " ") : code)
        end
      end

      # Layout: everything `super-slim format` rewrites.

      class Indentation < Rule
        def offenses(document, _source)
          document.outline.each_with_index.filter_map do |info, lineno|
            next unless info&.kind == :structure

            line = document.lines[lineno - 1]
            indent = 0
            indent += 1 while line.getbyte(indent) == Parser::SPACE_BYTE
            expected = info.depth * Formatter::INDENT_WIDTH
            offense(document, lineno, "Indent with #{expected} spaces, not #{indent}") if indent != expected
          end
        end
      end

      class Tab < Rule
        def offenses(document, source)
          return [] unless source.include?("\t")

          each_line(document).filter_map { |line, lineno| offense(document, lineno, "Indent with spaces, not tabs") if line.match?(/\A *[\t ]*\t/) }
        end
      end

      class TrailingWhitespace < Rule
        def offenses(document, source)
          # Whitespace ending a line is in one of these, as are a few more files (a \r anywhere): they only skip files.
          # A string search is faster than any regexp here.
          return [] unless source.include?(" \n") || source.include?("\t\n") || source.include?("\r") || source.include?("\f") ||
            source.include?("\v") || source.end_with?(" ", "\t")

          each_line(document).filter_map do |line, lineno|
            next unless line.match?(/\s\z/)

            rendered = document.outline[lineno].text || document.outline[lineno].kind == :text
            offense(document, lineno, rendered ? "Trailing whitespace renders: write it with `'` or `>` instead" : "Remove trailing whitespace")
          end
        end
      end

      class EmptyLines < Rule
        def offenses(document, _source)
          previous_blank = true
          document.outline.each_with_index.filter_map do |info, lineno|
            next unless info

            blank = info.kind == :blank
            extra = blank && previous_blank
            previous_blank = blank
            offense(document, lineno, "Remove this extra empty line") if extra
          end
        end
      end

      class TrailingBlankLines < Rule
        def offenses(document, source)
          return [] if source.empty?
          return [offense(document, source.lines.size, "End the file with a newline")] unless source.end_with?("\n")

          source.match?(/\r?\n\r?\n\z/) ? [offense(document, source.lines.size, "Remove the empty lines at the end of the file")] : []
        end
      end

      class ControlStatementSpacing < Rule
        TAG_OUTPUT = /\A(\s*)(==?)(['<>]*)(\s*)(?=\S)/
        # [\s\0]* is what String#lstrip strips.
        UNSPACED_CONTROL = /\A[\s\0]*-(?=\S)/
        UNSPACED_OUTPUT = /\A[\s\0]*((?>==?[<>]*))(?=\S)/

        def offenses(document, _source)
          document.outline.each_with_index.filter_map do |info, lineno|
            next unless info

            line = document.lines[lineno - 1]
            if info.output_column
              next unless line[info.output_column..] =~ TAG_OUTPUT

              offense(document, lineno, "Put a space before and after `#{$2}`") if $1.empty? || $4.empty?
            elsif info.kind == :structure
              case line
              when UNSPACED_CONTROL then offense(document, lineno, "Put a space after `-`")
              when UNSPACED_OUTPUT then offense(document, lineno, "Put a space after `#{$1}`")
              end
            end
          end
        end
      end

      class RedundantDiv < Rule
        # [\s\0]* is what String#lstrip strips.
        REDUNDANT_DIV = /\A[\s\0]*div(?=[.#][\p{Word}-])/

        def offenses(document, _source)
          document.outline.each_with_index.filter_map do |info, lineno|
            next unless info&.kind == :structure && document.lines[lineno - 1].match?(REDUNDANT_DIV)

            offense(document, lineno, "`div` is implied by the `.class` or `#id` shortcut")
          end
        end
      end

      # Slim-lint's rules on code and tags.

      class LineLength < Rule
        DEFAULTS = {enabled: true, max: 120}.freeze

        # A disable comment is for the linter: naming LineLength for its long reason would also silence the next line.
        # It counts as one when it names real rules only, and its reason may go on in lines nested below it.
        def offenses(document, _source)
          max = options[:max]
          directive_depth = nil
          each_line(document).filter_map do |line, lineno|
            info = document.outline[lineno]
            if info&.kind == :structure
              directive_depth = nil if directive_depth && info.depth <= directive_depth
              directive_depth = info.depth if directive_depth.nil? && directive?(line)
              next if directive_depth == info.depth
            end
            next if line.length <= max || directive_depth

            offense(document, lineno, "Line is too long [#{line.length}/#{max}]")
          end
        end

        private

        def directive?(line)
          return false unless (directive = line.match(DISABLE_DIRECTIVE))

          rule_names = directive[1].to_s.split(DIRECTIVE_REASON, 2).first.to_s.scan(/[^[:space:],]+/)
          rule_names.any? && rule_names.all? { |name| Rules.all.any? { _1.rule_name == name } }
        end
      end

      class CommentControlStatement < Rule
        ALLOWED = /\A\s*#\s*(rubocop:|Template Dependency:)/

        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node,|
            next unless node.is_a?(AST::Control) && node.code.match?(/\A\s*#/) && !node.code.match?(ALLOWED)

            offense(document, document.line_of(node), "Write comments with `/`, not `- #`: they cost nothing at render time")
          end
        end
      end

      class EmptyControlStatement < Rule
        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node,|
            offense(document, document.line_of(node), "Remove this empty `-`") if node.is_a?(AST::Control) && node.code.strip.empty?
          end
        end
      end

      class ConsecutiveControlStatements < Rule
        DEFAULTS = {enabled: true, max: 2}.freeze

        def offenses(document, _source)
          sibling_lists = [document.nodes, *document.visits.filter_map { |node,| Document.children_of(node) }]
          sibling_lists.select! { |siblings| siblings.count { flat_control?(_1) } > options[:max] }
          sibling_lists.flat_map do |siblings|
            siblings.chunk_while { |node, following| flat_control?(node) && flat_control?(following) }
              .filter_map do |run|
                next unless run.size > options[:max] && flat_control?(run.first)

                offense(document, document.line_of(run.first), "Merge these #{run.size} lines of Ruby into a `ruby:` block")
              end
          end
        end

        private

        def flat_control?(node)
          node.is_a?(AST::Control) && AST.empty?(node.children)
        end
      end

      class TagCase < Rule
        def offenses(document, _source)
          return [] if document.xml?

          document.enum_for(:each_node).filter_map do |node, ancestors|
            next unless node.is_a?(AST::Tag) && node.name.match?(/[A-Z]/)
            next if ancestors.inside_svg

            offense(document, document.line_of(node), "Write `#{node.name.downcase}` in lowercase")
          end
        end
      end

      class InstanceVariables < Rule
        def offenses(document, _source)
          return [] unless document.partial?

          # One offense a line of Ruby, for its first variable: a tag may read the same one in two attributes.
          enum_for(:each_ruby, document).flat_map do |code, lineno|
            first_variable_by_line(code).map do |line, variable|
              offense(document, lineno + line - 1, "Pass `#{variable}` to the partial as a local")
            end
          end.uniq
        end

        private

        # Lexed rather than matched: "npm/@scope/package" and "@alice" hold no variable.
        def first_variable_by_line(code)
          variable_by_line = {}
          return variable_by_line unless code.include?("@")

          prism_as_utf8(:lex, code).value.each do |token,|
            # An `@` that no name follows is lexed as one too: `@<%= name %>` in a generator's template.
            next unless token.type == :INSTANCE_VARIABLE && token.value != "@"

            # 2026-11: as for constant names, a `coding` comment Prism 0.19 still reads leaves the name in its encoding.
            variable_by_line[token.location.start_line] ||= token.value.dup.force_encoding(Encoding::UTF_8).scrub
          end
          variable_by_line
        end
      end

      class StrictLocals < Rule
        DEFAULTS = {enabled: false}.freeze

        def offenses(document, _source)
          return [] if !document.partial? || document.lines.any? { _1.match?(%r{\A\s*/#\s*locals:}) }

          # On the first line of code, below the comments where a disable comment goes.
          lineno = (1..document.lines.size).find { document.outline[_1]&.kind == :structure && !document.lines[_1 - 1].match?(Parser::CODE_COMMENT) }
          # A partial of comments only renders nothing, and takes no local.
          return [] unless lineno

          [offense(document, lineno, "Declare the partial's locals: `/# locals: (name:)`")]
        end
      end

      class UnusedLocals < Rule
        SIGNATURE = %r{\A\s*/#\s*locals:\s*(\(.*\))\s*\z}

        def offenses(document, _source)
          return [] unless (lineno = document.lines.index { _1.match?(SIGNATURE) })

          definition = Prism.parse("def _#{document.lines[lineno][SIGNATURE, 1]}; end").value.statements&.body&.first
          return [] unless definition.is_a?(Prism::DefNode) && definition.parameters

          declared = definition.parameters.keywords.map(&:name)
          # A default can read another local: `(post:, title: post.title)`.
          read = Set.new
          definition.parameters.keywords.each { read.merge(names_read(_1.value)) if _1.respond_to?(:value) }
          each_ruby(document) { |code,| read.merge(names_read(code)) }
          # `binding.local_variable_get(:class)` reads a local named after a keyword.
          return [] if read.include?(:local_assigns) || read.include?(:binding)

          (declared - read.to_a).map { offense(document, lineno + 1, "The local `#{_1}` is declared but never read") }
        end

        private

        # A partial reads its locals as methods without receiver nor arguments, the shorthand `post:` included, or as
        # variables once code has assigned them.
        def names_read(code_or_node)
          names = Set.new
          each_prism_node(code_or_node) do |node|
            case node
            when Prism::LocalVariableReadNode then names << node.name
            when Prism::CallNode then names << node.name if node.receiver.nil? && node.arguments.nil?
            end
          end
          names
        end
      end

      # HTML and accessibility, after Herb, erb_lint and eslint-plugin-jsx-a11y.

      class DuplicateId < Rule
        def offenses(document, _source)
          branch_by_id = {}
          enum_for(:each_tag, document).flat_map do |tag, ancestors|
            branch = ancestors.control
            literal_attributes(tag, "id").filter_map do |attribute|
              id = literal_value(attribute)
              if branch_by_id.key?(id) && branch_by_id[id].equal?(branch)
                offense(document, document.line_of(tag), "The id `#{id}` is already used in this template")
              else
                branch_by_id[id] = branch
                nil
              end
            end
          end
        end
      end

      class ImageAlt < Rule
        def offenses(document, _source)
          missing_attribute(document, "img", "alt", 'Describe the image with `alt`, or mark it decorative with `alt=""`')
        end
      end

      class IframeTitle < Rule
        def offenses(document, _source)
          missing_attribute(document, "iframe", "title", "Name the frame with `title`")
        end
      end

      # After eslint-plugin-jsx-a11y's anchor-is-valid: `href="#"` and `javascript:` only stand in for a click handler.
      class AnchorHref < Rule
        PLACEHOLDER = /\A\s*(?:#|javascript:.*)\z/im

        def offenses(document, _source)
          placeholders = enum_for(:each_tag, document, "a").flat_map do |tag,|
            literal_attributes(tag, "href").filter_map do |attribute|
              next unless (href = literal_value(attribute)).match?(PLACEHOLDER)

              target = href.strip.start_with?("#") ? '`href="#"`' : "A `javascript:` URL"
              offense(document, document.line_of(tag), "#{target} goes nowhere: use a `button` for actions")
            end
          end
          missing_attribute(document, "a", "href", "A link without `href` is not a link: use a `button` for actions") + placeholders
        end
      end

      class ButtonType < Rule
        DEFAULTS = {enabled: false}.freeze

        def offenses(document, _source)
          missing_attribute(document, "button", "type", 'Say what the button does with `type="button"` or `type="submit"`')
        end
      end

      class NestedLinks < Rule
        def offenses(document, _source)
          enum_for(:each_tag, document, "a").filter_map do |tag, ancestors|
            next unless ancestors.inside_link

            offense(document, document.line_of(tag), "Links cannot contain links")
          end
        end
      end

      # Slim refuses to compile a tag that names an attribute twice, `class` aside, which it merges.
      class DuplicateAttribute < Rule
        MERGED = %w[class].freeze

        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            next [] if tag.attributes.size < 2
            # With a splat, or a `data` or `aria` hash, attributes merge when the page renders, without an error.
            next [] if tag.attributes.any? { _1.is_a?(AST::Splat) || (_1.is_a?(AST::CodeAttribute) && Compiler::HYPHENATED_ATTRIBUTES.include?(_1.name)) }

            names = attribute_names(tag)
            next [] if names.uniq.size == names.size

            names.reject { MERGED.include?(_1) }.tally.filter_map do |name, count|
              offense(document, document.line_of(tag), "`#{name}` is given twice: Slim fails with “Multiple #{name} attributes specified”") if count > 1
            end
          end
        end
      end

      # After Herb's html-no-nested-forms. A `button_to` renders a form of its own.
      class NestedForms < Rule
        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node, ancestors|
            next unless ancestors.inside_form

            if node.is_a?(AST::Tag) && node.name == "form"
              offense(document, document.line_of(node), "A form inside a form: browsers drop the inner `form`, and its fields submit with the outer one")
            elsif node.is_a?(AST::Output) && (helper = node.code[FORM_HELPER])
              offense(document, document.line_of(node),
                "`#{helper.strip}` renders a form, inside another form: browsers drop it, and its button submits the outer one")
            end
          end
        end
      end

      # The HTML parser closes an open `p` before these elements: the page is not built as written.
      class BlockInParagraph < Rule
        def offenses(document, _source)
          # XHTML closes a `p` only where it is written.
          return [] if document.xml?

          enum_for(:each_tag, document).filter_map do |tag, ancestors|
            next unless ancestors.inside_paragraph && PARAGRAPH_CLOSERS.include?(tag.name)

            offense(document, document.line_of(tag),
              "Browsers close the `p` before this `#{tag.name}`, and leave the rest outside it: make the paragraph a `div`")
          end
        end
      end

      # After Herb's html-details-has-summary.
      class DetailsSummary < Rule
        def offenses(document, _source)
          enum_for(:each_tag, document, "details").filter_map do |tag,|
            children = (tag.content || []).reject { _1 == AST::NEWLINE || _1.is_a?(AST::Comment) }
            # Code may render the summary.
            next if children.any? { _1.is_a?(AST::Output) || _1.is_a?(AST::Control) || _1.is_a?(AST::InlineHtml) }
            next if children.any? { _1.is_a?(AST::Tag) && _1.name == "summary" }

            offense(document, document.line_of(tag), "Give `details` a `summary`: browsers label it with a generic “Details” without one")
          end
        end
      end

      # After Herb's html-no-aria-hidden-on-focusable: the keyboard still reaches what screen readers no longer announce.
      class AriaHiddenFocusable < Rule
        FOCUSABLE_TAGS = %w[button select textarea iframe summary].freeze
        DISABLEABLE_TAGS = %w[button input select textarea].freeze
        INTEGER = /\A\s*[-+]?\d+\s*\z/

        def offenses(document, _source)
          enum_for(:each_tag, document).filter_map do |tag,|
            next unless literal_attributes(tag, "aria-hidden").any? { literal_value(_1).strip == "true" } && focusable?(tag)

            offense(document, document.line_of(tag),
              "`aria-hidden` hides this `#{tag.name}` from screen readers, not from the keyboard: remove it, or the element from the tab order")
          end
        end

        private

        def focusable?(tag)
          # Browsers ignore a tabindex that is not a whole number.
          tabindex = literal_attributes(tag, "tabindex").find { literal_value(_1).match?(INTEGER) }
          return literal_value(tabindex).to_i >= 0 if tabindex

          names = attribute_names(tag)
          return false if DISABLEABLE_TAGS.include?(tag.name) && names.include?("disabled")
          return FOCUSABLE_TAGS.include?(tag.name) || (tag.name == "a" && names.include?("href")) unless tag.name == "input"

          # A type the template computes may be `hidden`.
          types = tag.attributes.select { _1.respond_to?(:name) && _1.name == "type" }
          types.all? { (type = literal_value(_1)) && !type.strip.casecmp?("hidden") }
        end
      end

      # After Herb's a11y-svg-has-accessible-text: an inline icon is read out as an unnamed image, or as its shapes.
      class SvgAccessibleName < Rule
        # An svg takes its name from ARIA or a `title` child, not from a `title` attribute.
        NAMING_ATTRIBUTES = %w[aria-label aria-labelledby].freeze
        HIDING_ROLES = %w[presentation none].freeze

        def offenses(document, _source)
          # An SVG file or an XML feed is no page that screen readers walk through.
          return [] if document.xml? || document.path.to_s.end_with?(".svg.slim")

          enum_for(:each_tag, document, "svg").filter_map do |tag, ancestors|
            next if ancestors.inside_svg || splat?(tag) || named_or_hidden?(tag)

            offense(document, document.line_of(tag), 'Name the `svg` with `aria-label` or a `title` inside it, or hide a decorative one with `aria-hidden="true"`')
          end
        end

        private

        def named_or_hidden?(tag)
          tag.attributes.any? { _1.respond_to?(:name) && NAMING_ATTRIBUTES.include?(_1.name) && literal_value(_1) != "" } ||
            literal_attributes(tag, "aria-hidden").any? { literal_value(_1).strip.casecmp?("true") } ||
            # Slim renders `aria-hidden=true` as a bare attribute, which AriaBooleanValue reports.
            tag.attributes.any? { _1.is_a?(AST::CodeAttribute) && _1.name == "aria-hidden" } ||
            literal_attributes(tag, "role").any? { HIDING_ROLES.include?(literal_value(_1).strip.downcase) } ||
            (tag.content || []).any? { _1.is_a?(AST::Tag) && _1.name == "title" }
        end
      end

      # After Herb's html-no-empty-headings. A heading JavaScript fills, with an `id` or a `data-` attribute to find
      # it by, is left alone.
      class EmptyHeading < Rule
        HEADING = /\Ah[1-6]\z/
        NAMED_OR_FILLED = %w[id aria-hidden aria-label aria-labelledby title].freeze

        def offenses(document, _source)
          enum_for(:each_tag, document).filter_map do |tag,|
            next unless tag.name.match?(HEADING)
            next unless (tag.content || []).all? { _1 == AST::NEWLINE || _1.is_a?(AST::Comment) }

            names = attribute_names(tag)
            next if splat?(tag) || names.intersect?(NAMED_OR_FILLED) || names.any? { _1.start_with?("data-") }

            offense(document, document.line_of(tag), "An empty `#{tag.name}` is announced as a heading with nothing to say: give it text, or remove it")
          end
        end
      end

      class Autofocus < Rule
        DEFAULTS = {enabled: false}.freeze
        OFF_CODE = /\A\s*\(?\s*(?:false|nil)\s*\)?\s*\z/

        def offenses(document, _source)
          enum_for(:each_tag, document).filter_map do |tag, ancestors|
            autofocus = tag.attributes.find { _1.respond_to?(:name) && _1.name == "autofocus" } or next
            next if autofocus.is_a?(AST::CodeAttribute) && OFF_CODE.match?(autofocus.code)
            # HTML asks for autofocus in a dialog, where focus must land somewhere.
            next if tag.name == "dialog" || ancestors.inside_dialog

            offense(document, document.line_of(tag), "`autofocus` moves keyboard and screen reader users past everything above the field: let them reach it")
          end
        end
      end

      # After Herb's a11y-avoid-generic-link-text: screen readers list a page's links on their own, out of context.
      class GenericLinkText < Rule
        DEFAULTS = {enabled: false}.freeze
        GENERIC_TEXTS = ["click", "click here", "details", "here", "learn more", "link", "more", "more info",
          "more information", "read more", "this", "this link"].freeze
        ARIA_LABEL = /aria-label|aria:\s*\{[^}]*\blabel(?:ledby)?:/
        LINK_TO_TEXT = /\A\s*link_to[ (]\s*(["'])([^"'#\\]+)\1/

        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node,|
            text = link_text(node) or next
            next unless GENERIC_TEXTS.include?(text.downcase.gsub(/[[:punct:]]+/, " ").squeeze(" ").strip)

            offense(document, document.line_of(node), "`#{text.strip}` says nothing once a screen reader lists the links: name where the link goes")
          end
        end

        private

        def link_text(node)
          case node
          when AST::Output
            node.code[LINK_TO_TEXT, 2] unless node.children&.any? { _1 != AST::NEWLINE } || node.code.match?(ARIA_LABEL)
          when AST::Tag
            return unless node.name == "a" && !splat?(node) && !attribute_names(node).intersect?(%w[aria-label aria-labelledby])

            children = (node.content || []).flat_map { _1.is_a?(AST::TextBlock) ? _1.children : [_1] }.reject { _1 == AST::NEWLINE }
            children.map { _1.text.strip }.join(" ") if children.any? && children.all?(AST::Text) && children.none? { _1.text.include?('#{') }
          end
        end
      end

      class PositiveTabindex < Rule
        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            literal_attributes(tag, "tabindex").filter_map do |attribute|
              next unless literal_value(attribute).to_i.positive?

              offense(document, document.line_of(tag), "A positive `tabindex` breaks the reading order: use 0 or -1")
            end
          end
        end
      end

      class BooleanAttributeValue < Rule
        BOOLEAN_ATTRIBUTES = %w[allowfullscreen async autofocus autoplay checked controls default defer disabled formnovalidate
          hidden inert ismap loop multiple muted nomodule novalidate open playsinline readonly required
          reversed selected].freeze

        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            tag.attributes.filter_map do |attribute|
              next unless attribute.respond_to?(:name) && BOOLEAN_ATTRIBUTES.include?(attribute.name)
              next unless ["", attribute.name].include?(literal_value(attribute))

              offense(document, document.line_of(tag), "Write `#{attribute.name}=true`, or `#{attribute.name}` alone inside an attribute list")
            end
          end
        end
      end

      # Slim renders `aria-atomic=true` as a bare `aria-atomic` and drops `aria-hidden=false`: ARIA reads the string.
      class AriaBooleanValue < Rule
        BOOLEAN_CODES = %w[true false].freeze

        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            tag.attributes.filter_map do |attribute|
              next unless attribute.is_a?(AST::CodeAttribute) && attribute.name.start_with?("aria-")
              next unless BOOLEAN_CODES.include?(value = attribute.code.strip)

              offense(document, document.line_of(tag), "Write `#{attribute.name}=\"#{value}\"`: Slim renders `#{attribute.name}=#{value}` #{(value == "true") ? "without a value" : "as no attribute at all"}")
            end
          end
        end
      end

      class AriaRole < Rule
        ROLES = %w[alert alertdialog application article banner blockquote button caption cell checkbox code columnheader
          combobox complementary contentinfo definition deletion dialog document emphasis feed figure form generic
          grid gridcell group heading img insertion link list listbox listitem log main marquee math menu menubar
          menuitem menuitemcheckbox menuitemradio meter navigation none note option paragraph presentation
          progressbar radio radiogroup region row rowgroup rowheader scrollbar search searchbox separator slider
          spinbutton status strong subscript superscript switch tab table tablist tabpanel term textbox time timer
          toolbar tooltip tree treegrid treeitem].freeze

        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            literal_attributes(tag, "role").flat_map do |attribute|
              literal_value(attribute).split.filter_map do |role|
                next if ROLES.include?(role) || role.start_with?("doc-", "graphics-")

                offense(document, document.line_of(tag), "`#{role}` is not an ARIA role")
              end
            end
          end
        end
      end

      class AriaAttribute < Rule
        ATTRIBUTES = %w[activedescendant atomic autocomplete braillelabel brailleroledescription busy checked colcount
          colindex colindextext colspan controls current describedby description details disabled
          dropeffect errormessage expanded flowto grabbed haspopup hidden invalid keyshortcuts label
          labelledby level live modal multiline multiselectable orientation owns placeholder posinset
          pressed readonly relevant required roledescription rowcount rowindex rowindextext rowspan selected
          setsize sort valuemax valuemin valuenow valuetext].map { "aria-#{_1}" }.freeze

        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            attribute_names(tag).filter_map do |name|
              next unless name.start_with?("aria-") && !ATTRIBUTES.include?(name)

              offense(document, document.line_of(tag), "`#{name}` is not an ARIA attribute")
            end
          end
        end
      end

      class DeprecatedClasses < Rule
        DEFAULTS = {enabled: true, classes: {}}.freeze

        # A key ending in `*` matches every class with that prefix, and carries the rest over: `ml-*: ms-*`.
        def initialize(options)
          super
          prefixed, exact = Hash(options[:classes]).partition { |deprecated,| deprecated.end_with?("*") }
          @replacement_by_class = exact.to_h
          # The longest prefix wins: `badge-light-*` over `badge-*`.
          @prefixed_replacements = prefixed.map { |deprecated, replacement| [deprecated.delete_suffix("*"), replacement] }.sort_by { -_1.first.size }
        end

        def offenses(document, _source)
          return [] if @replacement_by_class.empty? && @prefixed_replacements.empty?

          enum_for(:each_tag, document).flat_map do |tag,|
            literal_attributes(tag, "class").flat_map { literal_value(_1).split }.filter_map do |css_class|
              next unless (replacement = replacement_of(css_class))

              offense(document, document.line_of(tag), "`#{css_class}` is deprecated: use `#{replacement}`")
            end
          end
        end

        private

        def replacement_of(css_class)
          return @replacement_by_class[css_class] if @replacement_by_class.key?(css_class)

          prefix, replacement = @prefixed_replacements.find { |prefix,| css_class.start_with?(prefix) }
          replacement&.sub("*", css_class.delete_prefix(prefix))
        end
      end

      class DeprecatedAttributes < Rule
        DEFAULTS = {enabled: true, attributes: {}}.freeze

        def initialize(options)
          super
          @replacement_by_attribute = Hash(options[:attributes])
        end

        def offenses(document, _source)
          return [] if @replacement_by_attribute.empty?

          enum_for(:each_tag, document).flat_map do |tag,|
            attribute_names(tag).filter_map do |name|
              next unless (replacement = @replacement_by_attribute[name])

              offense(document, document.line_of(tag), "`#{name}` is deprecated: use `#{replacement}`")
            end
          end
        end
      end

      class InlineStyles < Rule
        DEFAULTS = {enabled: false}.freeze

        def offenses(document, _source)
          enum_for(:each_tag, document).filter_map do |tag,|
            offense(document, document.line_of(tag), "Move inline styles to a stylesheet") if literal_attributes(tag, "style").any?
          end
        end
      end

      class InlineEventHandlers < Rule
        DEFAULTS = {enabled: false}.freeze
        HANDLER = /\Aon[a-z]+\z/i

        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            attribute_names(tag).grep(HANDLER).map do |name|
              offense(document, document.line_of(tag), "Move the `#{name}` handler to JavaScript: a strict Content Security Policy blocks it")
            end
          end
        end
      end

      class UnescapedOutput < Rule
        DEFAULTS = {enabled: false}.freeze
        SKIPS_ESCAPING = /\.html_safe\b|(?<![\w.:@])raw[ (]/
        MESSAGE = "skips HTML escaping: output with `=`, or render HTML from a translation key ending in `_html`"

        def offenses(document, _source)
          document.enum_for(:each_node).flat_map do |node, ancestors|
            reasons_of(node, ancestors).map { offense(document, line_near(document, node, ancestors), "#{_1} #{MESSAGE}") }
          end
        end

        private

        def reasons_of(node, ancestors)
          case node
          when AST::Output then [*("`==`" unless node.escape), *code_reason(node.code)]
          when AST::Control then code_reason(node.code)
          when AST::Tag then node.attributes.flat_map { attribute_reasons(_1) }
          when AST::InlineHtml then text_reasons(node.text)
          # The text of a `ruby:` block is code, read whole with the block. In a script, `\#{{}}` around
          # `to_json` is what UnsafeScriptInterpolation asks for.
          when AST::Text
            ruby_block?(ancestors.last) ? [] : text_reasons(node.text, script: ancestors.inside_script)
          when AST::Embedded
            [*node.attributes.flat_map { attribute_reasons(_1) }, *(code_reason(ruby_block_code(node)) if ruby_block?(node))]
          else []
          end
        end

        def attribute_reasons(attribute)
          case attribute
          when AST::CodeAttribute then [*("`==`" unless attribute.escape), *code_reason(attribute.code)]
          when AST::QuotedAttribute then text_reasons(attribute.text, escape: attribute.escape)
          when AST::Splat then code_reason(attribute.code)
          else []
          end
        end

        # `==` before literal text skips escaping nothing but what the author wrote: only interpolations count.
        def text_reasons(text, escape: true, script: false)
          Compiler.interpolation_parts(text).flat_map do |kind, code, escape_interpolation|
            next [] unless kind == :dynamic
            next code_reason(code) if script && !escape_interpolation && code.match?(UnsafeScriptInterpolation::SAFE_RAW_CODE)

            [*("`==`" unless escape), *("`\#{{}}`" unless escape_interpolation), *code_reason(code)]
          end.uniq
        end

        def code_reason(code)
          return [] unless (call = code[SKIPS_ESCAPING])

          [call.start_with?(".") ? "`html_safe`" : "`raw`"]
        end
      end

      # After Herb's erb-no-unsafe-js-attribute. The browser decodes an attribute's entities before it runs it as
      # JavaScript: HTML escaping turns a quote into `&#39;`, which comes back as a quote that ends the string.
      class UnsafeJavaScriptAttribute < Rule
        HANDLER = /\Aon[a-z]+\z/i
        URL_ATTRIBUTES = %w[href src action formaction].freeze
        JAVASCRIPT_URL = /\A\s*javascript:/i
        # Ruby that comes out as a JavaScript value: JSON, an escaped string, a number, or a string literal.
        # json_escape and escape_javascript keep a value inside a string, not outside one: they don't count.
        SAFE_CODE = /(?:\.to_json|\.to_i|\.to_f)\s*\z|\A\s*(?:\d+|true|false|nil|(["'])[^"'#\\]*\1)\s*\z/

        def offenses(document, _source)
          enum_for(:each_tag, document).flat_map do |tag,|
            tag.attributes.filter_map do |attribute|
              next unless attribute.respond_to?(:name) && javascript?(attribute) && unsafe?(attribute)

              place = attribute.name.match?(HANDLER) ? "`#{attribute.name}`" : "a `javascript:` URL"
              offense(document, document.line_of(tag),
                "Ruby in #{place} runs as JavaScript, which HTML escaping does not protect: pass it through `to_json`, or move the handler to JavaScript")
            end
          end
        end

        private

        def javascript?(attribute)
          attribute.name.match?(HANDLER) ||
            (URL_ATTRIBUTES.include?(attribute.name) && attribute.is_a?(AST::QuotedAttribute) && attribute.text.match?(JAVASCRIPT_URL))
        end

        def unsafe?(attribute)
          case attribute
          when AST::CodeAttribute then !attribute.code.strip.sub(/\A\((.*)\)\z/m, '\1').match?(SAFE_CODE)
          when AST::QuotedAttribute
            Compiler.interpolation_parts(attribute.text).any? { |kind, code| kind == :dynamic && !code.match?(SAFE_CODE) }
          else false
          end
        end
      end

      # After Herb's erb-no-unsafe-script-interpolation. In a `javascript:` block or a `script` tag, `#{}` writes
      # `&quot;` and `&#39;` into JavaScript strings, and lets Ruby outside quotes through as code.
      class UnsafeScriptInterpolation < Rule
        DEFAULTS = {enabled: false}.freeze
        # Rails' to_json escapes <, > and &, so that a value cannot close the script. json_escape and escape_javascript
        # keep a value inside a string, not outside one.
        SAFE_RAW_CODE = /\.to_json\s*\z|\A\s*json_escape\(.*\.to_json\)\s*\z/m
        NUMBER_CODE = /\.to_[if]\s*\z|\A\s*\d+\s*\z/

        def offenses(document, _source)
          document.enum_for(:each_node).flat_map do |node,|
            next [] unless script?(node)

            each_script_text(node, document.line_of(node)).flat_map do |text, lineno|
              Compiler.interpolation_parts(text.text).filter_map do |kind, code, escape|
                next unless kind == :dynamic && (message = message_for(code, escape))

                offense(document, lineno, message)
              end
            end
          end
        end

        private

        def script?(node)
          (node.is_a?(AST::Embedded) && node.engine == "javascript") || (node.is_a?(AST::Tag) && node.name == "script" && javascript_type?(node))
        end

        # The texts of the script with their lines: each line of a block follows a newline.
        def each_script_text(node, lineno)
          children = node.is_a?(AST::Tag) ? node.content : node.children
          texts = []
          (children || []).flat_map { _1.is_a?(AST::TextBlock) ? _1.children : [_1] }.each do |child|
            if child == AST::NEWLINE
              lineno += 1
            elsif child.is_a?(AST::Text)
              texts << [child, lineno]
            end
          end
          texts
        end

        def message_for(code, escape)
          if escape
            return if code.match?(NUMBER_CODE)
            return "`\#{}` renders the quotes of `to_json` as `&quot;`: write `\#{{#{code.strip}}}`" if code.match?(/\.to_json\s*\z/)

            "`\#{}` in JavaScript writes HTML entities into strings and lets code through outside them: write `\#{{ value.to_json }}`"
          elsif !code.match?(SAFE_RAW_CODE)
            "`\#{{}}` writes Ruby into JavaScript as it is: write `\#{{ value.to_json }}`"
          end
        end
      end

      # After Herb's html-require-script-nonce and erb_lint's RequireScriptNonce, for apps whose Content Security
      # Policy allows scripts by nonce.
      class ScriptNonce < Rule
        DEFAULTS = {enabled: false}.freeze
        SCRIPT_HELPER = /\A\s*(javascript_tag|javascript_include_tag)\b/

        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node,|
            message = message_for(node) or next
            offense(document, document.line_of(node), "A Content Security Policy with nonces blocks this #{message}")
          end
        end

        private

        def message_for(node)
          case node
          when AST::Tag
            "script: give it `nonce=content_security_policy_nonce`" if node.name == "script" && javascript_type?(node) && !nonce?(node)
          when AST::Embedded
            "block: write `javascript nonce=content_security_policy_nonce:`" if node.engine == "javascript" && !nonce?(node)
          when AST::Output
            "script: pass `nonce: true` to `#{$1}`" if node.code =~ SCRIPT_HELPER && !node.code.include?("nonce")
          end
        end

        # `nonce=true` renders an empty nonce, which matches no policy.
        EMPTY_CODES = %w[true false nil].freeze

        def nonce?(node)
          node.attributes.any? do |attribute|
            next true if attribute.is_a?(AST::Splat)
            next false unless attribute.respond_to?(:name) && attribute.name == "nonce"

            case attribute
            when AST::CodeAttribute then !EMPTY_CODES.include?(attribute.code.strip)
            when AST::BooleanAttribute then false
            else literal_value(attribute) != ""
            end
          end
        end
      end

      class EmbeddedEngines < Rule
        DEFAULTS = {enabled: false, forbidden_engines: []}.freeze

        def offenses(document, _source)
          forbidden_engines = options[:forbidden_engines]
          document.enum_for(:each_node).filter_map do |node,|
            next unless node.is_a?(AST::Embedded) && forbidden_engines.include?(node.engine)

            offense(document, document.line_of(node), "The `#{node.engine}:` engine is forbidden here: move this code to a file of its own")
          end
        end
      end

      class HardcodedText < Rule
        DEFAULTS = {enabled: false}.freeze
        NOT_WORDS = /&(?:[a-z]+|#\d+|#x\h+);|<!\[CDATA\[|\]\]>|<[^<>]+>/i
        EXCERPT_LENGTH = 40

        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node, ancestors|
            next unless node.is_a?(AST::TextBlock) && !ancestors.inside_comment

            texts = node.children.grep(AST::Text).map(&:text)
            literal_texts = texts.flat_map { |text| Compiler.interpolation_parts(text).filter_map { |kind, literal| literal if kind == :static } }
            next unless literal_texts.join(" ").gsub(NOT_WORDS, "").match?(/\p{L}/)

            text = texts.join(" ").gsub(/\s+/, " ").strip
            excerpt = (text.length > EXCERPT_LENGTH) ? "#{text[0, EXCERPT_LENGTH]}…" : text
            offense(document, line_near(document, node, ancestors), "Translate `#{excerpt}` instead of writing it in the template")
          end
        end
      end

      # Matched by method name: an off-by-default rule, since a few of these also run on arrays.
      class DatabaseQueries < Rule
        DEFAULTS = {enabled: false}.freeze
        QUERY_METHODS = %i[where find_by find_by! find_sole_by pluck pick ids average calculate exists? find_each find_in_batches in_batches
          find_by_sql count_by_sql load_async async_count async_sum async_average async_minimum async_maximum async_pluck
          async_pick async_ids async_find_by_sql async_count_by_sql].to_set.freeze
        # Called on a constant, these read a model's table: `Tag.order(:name)`. `first!` and the like are left alone
        # elsewhere, as `first` is: on records the controller loaded, they run no query.
        RELATION_METHODS = %i[all unscoped order group limit includes preload eager_load joins left_joins left_outer_joins distinct
          first! last! take! second! third! fourth! fifth! forty_two! second_to_last! third_to_last!].to_set.freeze
        # A relation raises when these get no argument: `Cart.current.order.total` reads a record's attribute, and
        # `select(&:draft?)` filters an array.
        ARGUMENT_METHODS = %i[order reorder group regroup limit offset includes preload eager_load references joins left_joins
          left_outer_joins unscope select reselect rewhere having merge or and extending annotate create_with optimizer_hints
          with with_recursive].to_set.freeze
        # Anywhere in the chain, these return a fresh relation, a record read from the table or the model itself: `pluck`
        # after them queries, even on loaded records. `first!` and the like answer from loaded records, as `first` does.
        SCOPE_METHODS = (RELATION_METHODS.grep_v(/!\z/).to_set | ARGUMENT_METHODS | %i[reverse_order invert_where readonly
          lock strict_loading excluding without except only from in_order_of reset reload spawn dup clone scope default_scoped
          extract_associated page per paginate result accessible_by class model klass base_class find_signed find_signed!
          find_by_token_for find_by_token_for! find_or_create_by find_or_create_by! find_or_initialize_by create_or_find_by
          create_or_find_by! first_or_create first_or_create! first_or_initialize with_all_rich_text with_all_variant_records
          unattached constantize safe_constantize]).freeze
        # Reported only with the right arguments: a query `pluck` follows may be someone else's `average` or `calculate`.
        MAYBE_QUERIES = %i[average async_average calculate].to_set.freeze
        # 2026-12: types, not classes: Prism 0.19 has no `ItLocalVariableReadNode`, it reads `it` as a call.
        RECORDS_ROOT_TYPES = %i[instance_variable_read_node local_variable_read_node it_local_variable_read_node self_node].to_set.freeze
        # These too, unless the constant holds a value, which arrays and hashes answer as well.
        ENUMERABLE_METHODS = %i[find first last take sole count sum minimum maximum
          second third fourth fifth forty_two second_to_last third_to_last].to_set.freeze
        CALCULATIONS = %w[count sum average minimum maximum].to_set.freeze
        COLUMNS = [Prism::SymbolNode, Prism::InterpolatedSymbolNode, Prism::StringNode, Prism::InterpolatedStringNode].freeze
        # Ruby's and Rails' own classes, whose calls return values: `JSON.parse(json).first`, `I18n.available_locales.count`.
        # `Current` too, Rails' per-request attributes: `Current.user.name.first`, read like `current_user`.
        NOT_MODELS = %w[ActionController ActionDispatch ActionView ActiveModel ActiveSupport Array Base64 BigDecimal CSV Current
          Date DateTime Dir ENV ERB File Float Gem Hash I18n Integer JSON Kernel Loofah Math Mime Nokogiri Object OpenSSL Pathname
          Rack Rails Range Regexp SecureRandom Set Shellwords String Struct Thread Time URI YAML].to_set.freeze
        # An object the class builds, an element it holds, or what Rails knows of the model is not its table:
        # `Search.new(params).find(id)`, `Cache.instance.find(key)`, `Report.call(params).first`,
        # `Post.cache.fetch(:ids).first`, `Post.column_names.first`.
        NOT_SCOPES = %i[new build instance call [] fetch dig values_at
          model_name human_attribute_name name table_name primary_key column_names attribute_names columns columns_hash
          reflect_on_association reflect_on_all_associations].to_set.freeze
        # Where a scope chain stops: a listed name is reported already (`Post.where(a: 1).count` is one query, `Post.where`).
        CHAIN_STOPS = (NOT_SCOPES | QUERY_METHODS | RELATION_METHODS | ENUMERABLE_METHODS).freeze
        CAPITALS = /\A\p{Lu}[\p{Lu}\d_]*\z/
        ATTRIBUTE_NAME = /\A[a-z_]\w*\z/i

        def offenses(document, _source)
          calls_by_lineno = Hash.new { |hash, lineno| hash[lineno] = [] }
          each_ruby(document) do |code, lineno|
            each_prism_node(code) do |node|
              next unless node.is_a?(Prism::CallNode) && (call = query(node))

              calls_by_lineno[lineno + node.location.start_line - 1] << [node.message_loc.start_offset, call]
            end
          end
          # One offense a line, its calls in the order they are written: the tree is walked from the outermost.
          calls_by_lineno.keys.sort!.map! do |lineno|
            calls = calls_by_lineno[lineno].sort.map!(&:last).uniq
            offense(document, lineno, "#{calls.map { "`#{_1}`" }.join(", ")} #{(calls.size == 1) ? "queries" : "query"} " \
              "the database from the template: load the records in the controller")
          end
        end

        private

        def query(node)
          receiver = unparenthesized(node.receiver)
          return unless receiver

          constant = constant?(receiver)
          if QUERY_METHODS.include?(node.name)
            # `average` always names a column: `stats.average` is someone else's.
            return if (node.name == :average || node.name == :async_average) && node.arguments.nil?
            return if node.name == :calculate && !calculation?(node)
            return if (node.name == :pluck || node.name == :pick || node.name == :ids) && answered_from_records?(receiver, node)

            return constant ? labelled(receiver, node) : node.name.to_s
          end
          return unless RELATION_METHODS.include?(node.name) || ENUMERABLE_METHODS.include?(node.name)
          return if attribute_read?(node)

          if constant
            labelled(receiver, node) unless ENUMERABLE_METHODS.include?(node.name) && value?(receiver) && enumerable_call?(node)
          elsif (model, scopes = scoped_model(receiver))
            labelled(model, node, scopes)
          end
        end

        def attribute_read?(call)
          call.arguments.nil? && ARGUMENT_METHODS.include?(call.name)
        end

        # Rails answers `pluck`, `pick` and `ids` from loaded records only when they name attributes: `pluck("authors.name")`
        # or `pluck(Arel.sql("COUNT(*)"))` queries anyway. Records reached from a constant, or narrowed by a relation
        # method, are a fresh relation: `Post.published.pluck(:id)`, `@posts.order(:title).pluck(:id)`.
        def answered_from_records?(receiver, node)
          while receiver.is_a?(Prism::CallNode)
            # A query `query` reports ends the walk, so that each link of a chain is walked once. Any other builds what
            # `pluck` queries: `where(draft: true).pluck(:id)`, `Report.calculate(params).pluck(:id)`.
            if QUERY_METHODS.include?(receiver.name)
              return false unless receiver.receiver && !MAYBE_QUERIES.include?(receiver.name)

              receiver = nil
              break
            end
            return false if receiver.receiver && SCOPE_METHODS.include?(receiver.name) && !attribute_read?(receiver)
            # `find(id)` and `find_by_slug(slug)` read a record from the table, whose associations aren't loaded;
            # `find { }` is Enumerable's. Active Storage and Action Text name their scopes `with_attached_cover`,
            # `with_rich_text_body`.
            return false if (receiver.name == :find && receiver.block.nil? && receiver.arguments) ||
              receiver.name.start_with?("find_by_", "with_attached_", "with_rich_text_")

            receiver = unparenthesized(receiver.receiver)
          end
          # Records come from a method, an instance variable or a block's parameter; anything else (a constant, `||`,
          # a ternary) may build a relation.
          return false unless receiver.nil? || RECORDS_ROOT_TYPES.include?(receiver.type)

          node.arguments.nil? || node.arguments.arguments.all? do |argument|
            (argument.is_a?(Prism::SymbolNode) || argument.is_a?(Prism::StringNode)) && ATTRIBUTE_NAME.match?(utf8(argument.unescaped))
          end
        end

        # `Post.published` and the like: the scopes and class methods a model calls by the app's own names, back to
        # the model. Nil at a chain stop, at a method in capitals (`Nokogiri::HTML(body)`), at an operator or a setter,
        # which parentheses reach: `(Post.published.to_a - hidden).first`. The root comes first: most chains start at a record
        # (`post.comments.first`), and their names need no reading.
        def scoped_model(receiver)
          root = receiver
          while root.is_a?(Prism::CallNode)
            return if CHAIN_STOPS.include?(root.name)

            root = unparenthesized(root.receiver)
          end
          # In capitals, a constant followed by calls holds a value: `COUNTRIES.keys.first`.
          return unless constant?(root) && !CAPITALS.match?(constant_name(root)) && !NOT_MODELS.include?(root_name(root))

          scopes = []
          while receiver.is_a?(Prism::CallNode)
            return if (name = utf8(receiver.name)).match?(/\A(?:\p{Lu}|[\p{ASCII}&&[^a-z_]])|=\z/)

            scopes << name
            receiver = unparenthesized(receiver.receiver)
          end
          [root, scopes.reverse!]
        end

        # `(Post.published).count`: parentheses are worth their last expression.
        def unparenthesized(node)
          node = node.body&.body&.last while node.is_a?(Prism::ParenthesesNode)
          node
        end

        def root_name(constant)
          constant = constant.parent while constant.is_a?(Prism::ConstantPathNode) && constant?(constant.parent)
          constant_name(constant)
        end

        # `calculate(:sum, :rating)`: the operations Rails knows on a column it names, so that `taxes.calculate(:vat, price)`
        # and `stats.calculate(:average, scores)` pass.
        def calculation?(node)
          arguments = node.arguments&.arguments
          return false unless arguments&.size == 2

          operation, column = arguments
          (operation.is_a?(Prism::SymbolNode) || operation.is_a?(Prism::StringNode)) &&
            CALCULATIONS.include?(operation.unescaped.b.downcase) && COLUMNS.any? { column.is_a?(_1) }
        end

        def constant?(node)
          node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)
        end

        def labelled(constant, node, scopes = [])
          (path = constant_path(constant)) ? [path, *scopes, node.name].join(".") : node.name.to_s
        end

        # `Post::Comment` from its nodes, without the line breaks and comments written after a `::`; nil under a
        # namespace read from code (`record.class::Comment`). A loop, as a namespace can nest beyond the stack.
        def constant_path(constant)
          names = []
          while constant.is_a?(Prism::ConstantPathNode)
            names << constant_name(constant)
            constant = constant.parent
          end
          case constant
          when nil then names << ""
          when Prism::SelfNode then names << "self"
          when Prism::ConstantReadNode then names << constant_name(constant)
          else return
          end
          names.reverse!.join("::")
        end

        # `find(id)`, `sum(:amount)` and `take` only answer on a relation; an array finds with a block, sums its
        # elements and takes a count.
        def enumerable_call?(node)
          case node.name
          when :find then !node.block.nil?
          when :take then !node.arguments.nil?
          when :sum then node.arguments.nil? || node.arguments.arguments.none? { _1.is_a?(Prism::SymbolNode) || _1.is_a?(Prism::InterpolatedSymbolNode) }
          else true
          end
        end

        # A constant in capitals holds a value when it sits in a namespace or has an underscore: `Post::STATES`,
        # `MAX_SIZES`. Alone, it names a model: `FAQ`, `RSVP`.
        def value?(constant)
          name = constant_name(constant)
          CAPITALS.match?(name) && (name.include?("_") || (constant.is_a?(Prism::ConstantPathNode) && !constant.parent.nil?))
        end

        def constant_name(constant)
          # 2026-11: Prism 0.19 (Ruby 3.3) has no ConstantPathNode#name, and its child is a MissingNode in `Post::.count`.
          name = if constant.respond_to?(:name)
            constant.name
          elsif constant.child.is_a?(Prism::ConstantReadNode)
            constant.child.name
          end
          utf8(name)
        end

        # 2026-11: Prism 0.19 still reads a `coding` comment the blunting misses: templates are UTF-8 all the same.
        def utf8(name)
          name.to_s.dup.force_encoding(Encoding::UTF_8).scrub
        end
      end

      # After Herb's turbo-permanent-require-id: Turbo matches a permanent element across pages by its id.
      class TurboPermanentId < Rule
        def offenses(document, _source)
          enum_for(:each_tag, document).filter_map do |tag,|
            next unless permanent?(tag) && !attribute_names(tag).include?("id") && !splat?(tag)

            offense(document, document.line_of(tag), "Give this `data-turbo-permanent` element an `id`: Turbo keeps it across pages by its `id`, and replaces it without one")
          end
        end

        private

        # Slim leaves out an attribute whose value is false or nil.
        def permanent?(tag)
          tag.attributes.any? do |attribute|
            case attribute
            when AST::CodeAttribute
              (attribute.name == "data-turbo-permanent" && !RailsUjsAttributes::OFF_CODE.match?(attribute.code)) ||
                (attribute.name == "data" && attribute.code.match?(/\bturbo[_-]permanent["']?:\s*+(?!false\b|nil\b)/))
            when AST::BooleanAttribute, AST::StaticAttribute, AST::QuotedAttribute then attribute.name == "data-turbo-permanent"
            else false
            end
          end
        end
      end

      # After Herb's ujs-prefer-turbo-* and ujs-no-remote-attribute: Rails UJS read these attributes, Turbo ignores them.
      class RailsUjsAttributes < Rule
        DEFAULTS = {enabled: false}.freeze
        ADVICE_BY_ATTRIBUTE = {
          "data-confirm" => "write `data-turbo-confirm`",
          "data-method" => "write `data-turbo-method`, or use `button_to`",
          "data-remote" => "remove it, since Turbo submits every form with fetch",
          "data-disable-with" => "write `data-turbo-submits-with`"
        }.freeze
        HELPERS = %i[link_to link_to_if link_to_unless button_to button_tag button form_with form_for form_tag submit submit_tag].to_set.freeze
        OFF_CODE = /\A\s*\(?\s*(?:false|nil)\s*\)?\s*\z/

        def offenses(document, _source)
          attribute_offenses(document) + ruby_offenses(document)
        end

        private

        def attribute_offenses(document)
          enum_for(:each_tag, document).flat_map do |tag,|
            names = attribute_names(tag).select { ADVICE_BY_ATTRIBUTE.key?(_1) }
            names += tag.attributes.grep(AST::CodeAttribute).select { _1.name == "data" }.flat_map { data_attributes(Prism.parse(_1.code).value) }
            names.uniq!
            names.map { offense_for(document, document.line_of(tag), _1) }
          end
        end

        # `remote: true`, `data: {confirm: …}` and, on a link, `method:` in a helper's options.
        def ruby_offenses(document)
          offenses = []
          each_ruby(document) do |code, lineno|
            each_prism_node(code) do |node|
              next unless node.is_a?(Prism::CallNode) && HELPERS.include?(node.name)

              attributes = options_of(node).flat_map do |key, value|
                next [] if off?(value) && key != "local"

                case key
                when "data" then data_attributes(value)
                # form_with reads `local: false`, and ignores `remote:`.
                when "remote" then (node.name == :form_with) ? [] : ["data-remote"]
                when "local" then (node.name == :form_with && value.is_a?(Prism::FalseNode)) ? ["data-remote"] : []
                when "method" then node.name.start_with?("link_to") ? ["data-method"] : []
                else ADVICE_BY_ATTRIBUTE.key?(key) ? [key] : []
                end
              end
              attributes.uniq.each { offenses << offense_for(document, lineno + node.location.start_line - 1, _1) }
            end
          end
          offenses
        end

        # Options in braces too, and in form_with's `html:`.
        def options_of(call)
          pairs = (call.arguments&.arguments || []).select { _1.is_a?(Prism::KeywordHashNode) || _1.is_a?(Prism::HashNode) }.flat_map { pairs_of(_1) }
          pairs + pairs.filter_map { |key, value| pairs_of(value) if key == "html" && value.is_a?(Prism::HashNode) }.flatten(1)
        end

        # `remote: false` and `disable_with: false` render nothing.
        def off?(value)
          value.is_a?(Prism::FalseNode) || value.is_a?(Prism::NilNode)
        end

        def pairs_of(hash)
          hash.elements.filter_map do |element|
            next unless element.is_a?(Prism::AssocNode) && (key = key_name(element.key))

            [key, element.value]
          end
        end

        def key_name(node)
          case node
          when Prism::SymbolNode then node.unescaped
          when Prism::StringNode then node.unescaped
          end
        end

        def data_attributes(node)
          node = node.statements.body.first if node.is_a?(Prism::ProgramNode)
          node = node.body&.body&.first while node.is_a?(Prism::ParenthesesNode)
          return [] unless node.is_a?(Prism::HashNode) || node.is_a?(Prism::KeywordHashNode)

          pairs_of(node).filter_map do |key, value|
            attribute = "data-#{key.tr("_", "-")}"
            attribute if ADVICE_BY_ATTRIBUTE.key?(attribute) && !off?(value)
          end
        end

        def offense_for(document, lineno, attribute)
          offense(document, lineno, "`#{attribute}` is for Rails UJS, which Turbo ignores: #{ADVICE_BY_ATTRIBUTE.fetch(attribute)}")
        end
      end

      # Brakeman parses views with Slim, which refuses these lines: it reports the template and checks nothing in it.
      class SlimSyntax < Rule
        MESSAGE = "Slim, and so Brakeman, cannot read"
        # Their `do` is optional.
        LOOP = /\A(?:while|until|for)\b/

        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node, ancestors|
            next unless node.is_a?(AST::Output) || node.is_a?(AST::Control)
            next unless (reason = reason_of(document, node, ancestors))

            offense(document, line_near(document, node, ancestors), "#{MESSAGE} #{reason}")
          end
        end

        private

        def reason_of(document, node, ancestors)
          code = node.code
          if code.include?("\n") && !Parser.slim_continuation?(code.split("\n"))
            "code continued after an opening bracket: end each line but the last with a comma"
          elsif (comment_offset = Parser::RubyBrackets.code_comment_offset(code)) &&
              swallows_what_slim_adds?(document, node, ancestors, code, comment_offset)
            "a comment after code: move it to a line of its own"
          end
        end

        # Slim ends a `-` line with a newline: a comment there breaks the block only when it swallows the `do` Slim
        # adds, or changes whether Slim closes it with `end`, which Slim decides on the code comment included, unless
        # the next line (`- else`, `- rescue`) closes it instead.
        def swallows_what_slim_adds?(document, node, ancestors, code, comment_offset)
          return true if node.is_a?(AST::Output)

          code_before = code.byteslice(0, comment_offset).rstrip
          children = !AST.empty?(node.children)
          return true if children && !code_before.match?(Compiler::BLOCK_SELF_OPENING) && !code_before.match?(LOOP)

          slim_code = (children && !code.match?(Compiler::BLOCK_SELF_OPENING)) ? "#{code} do" : code
          slim_code.match?(Compiler::BLOCK_OPENING) != (code_before.match?(Compiler::BLOCK_OPENING) || (children && code_before.match?(LOOP))) &&
            !next_sibling_continues_the_block?(document, node, ancestors)
        end

        def next_sibling_continues_the_block?(document, node, ancestors)
          siblings = ancestors.last ? Document.children_of(ancestors.last) : document.nodes
          next_sibling = siblings[(siblings.index { _1.equal?(node) } + 1)..].find { _1 != AST::NEWLINE }
          next_sibling.is_a?(AST::Control) && next_sibling.code.match?(Compiler::BLOCK_CONTINUATION)
        end
      end

      # Ruby that a plainer line of Slim says better, after haml-lint.

      class UnnecessaryInterpolation < Rule
        # `'` and `|>` add a space after the text, `|<` one before.
        TEXT_MARKERS = /\A\s*(?:(')|\|)([<>]*)/

        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node, ancestors|
            next unless node.is_a?(AST::TextBlock)
            next unless (lineno = document.line_of(node) || document.line_of(ancestors.last))

            texts = node.children.grep(AST::Text)
            next unless texts.size == 1 && (code = lone_interpolation(texts.first.text))

            line = document.lines[lineno - 1]
            line = line.delete_prefix("\uFEFF") if lineno == 1
            offense(document, lineno, "Write `#{output_marker(line)} #{code}` instead of interpolating it alone")
          end
        end

        private

        def output_marker(line)
          return "=" unless (match = line.match(TEXT_MARKERS))

          leading = match[2].include?("<")
          trailing = match[1] || match[2].include?(">")
          "=#{"<" if leading}#{">" if trailing}"
        end

        # The code of an escaped interpolation that is the whole text: `#{{}}` would need `==`.
        def lone_interpolation(text)
          parts = Compiler.interpolation_parts(text)
          kind, code, escape = parts.first
          code.strip if parts.size == 1 && kind == :dynamic && escape && !code.strip.empty?
        end
      end

      class UnnecessaryStringOutput < Rule
        PLAIN_STRING = /\A(["'])([^"'\\#&<>\s](?:[^"'\\#&<>\n]*[^"'\\#&<>\s])?)\1\z/
        # Text starting with one of these, written inline after a tag, reads as attributes, output or a nested tag:
        # `span (note)`, `p x=1`, `p : x`.
        READ_AS_SYNTAX_AFTER_TAG = /\A(?:[(\[{=*\/:]|[^\s=]*\s*=)/
        OUTPUT_MARKERS = /\A\s*==?([<>']*)/

        def offenses(document, _source)
          document.enum_for(:each_node).filter_map do |node, ancestors|
            next unless node.is_a?(AST::Output) && AST.empty?(node.children) && node.code =~ PLAIN_STRING

            text = $2
            lineno = document.line_of(node)
            line = document.lines[lineno - 1]
            line = line.delete_prefix("\uFEFF") if lineno == 1
            # Set for an output on its tag's line, the last line of its attributes.
            output_column = document.outline[lineno]&.output_column
            inline = !output_column.nil?
            markers = (inline ? line[output_column..] : line)[OUTPUT_MARKERS, 1]
            # Inline, `=<` and `=>` put their space around the tag, which text can't.
            next if inline && markers.to_s.match?(/[<>]/)

            offense(document, lineno, message(text, inline, markers.to_s))
          end
        end

        private

        def message(text, inline, markers)
          if inline && text.match?(READ_AS_SYNTAX_AFTER_TAG)
            "Write the text `| #{text}` on its own line, under the tag: inline, Slim would read it as attributes or a tag"
          else
            leading = markers.include?("<")
            "Write the text `#{markers.include?(">") ? "'" : "|"}#{leading ? "  " : " "}#{text}` instead of outputting a string"
          end
        end
      end

      # Conditionals RuboCop would rewrite, but its plugin hands it each `-` line without the lines around it.

      module Conditionals
        CONDITIONAL = /\A\s*(?:if|unless)\s/
        CONDITION_PREFIX = "def _\n"
        ELSE = /\A\s*else\s*\z/

        private

        # Each conditional `-` line, the line after it at its depth, comments skipped, and its sub-lines.
        def each_conditional(document)
          [document.nodes, *document.visits.filter_map { |node,| Document.children_of(node) }].each do |siblings|
            next unless siblings.any?(AST::Control)

            lines = significant(siblings)
            lines.each_with_index do |node, index|
              yield node, lines[index + 1], significant(node.children) if node.is_a?(AST::Control) && node.code.match?(CONDITIONAL)
            end
          end
        end

        def significant(nodes)
          (nodes || []).reject { _1 == AST::NEWLINE || (_1.is_a?(AST::Control) && _1.code.match?(/\A\s*#/)) }
        end

        def else?(node)
          node.is_a?(AST::Control) && node.code.match?(ELSE)
        end

        def branch?(node)
          node.is_a?(AST::Control) && node.code.match?(/\A\s*(?:else|elsif)\b/)
        end

        # The keyword, and the condition after it on one line and its Prism node, as Ruby reads them in a method
        # body (`yield`); no condition when the line doesn't parse, holds a statement (`- if a; b`), a comment sits
        # inside the condition, or one of its line breaks means something (`(a\n b)`, a string across lines).
        def keyword_and_condition(code)
          keyword = code[/\w+/]
          result = Prism.parse("#{CONDITION_PREFIX}#{code}\nend\nend")
          return [keyword, nil] unless result.success?

          conditional = result.value.statements.body.first.body&.body&.first
          return [keyword, nil] unless conditional.is_a?(Prism::IfNode) || conditional.is_a?(Prism::UnlessNode)
          return [keyword, nil] if conditional.statements

          predicate = conditional.predicate
          return [keyword, nil] if result.comments.any? { _1.location.start_offset < predicate.location.end_offset }

          condition = predicate.slice
          return [keyword, nil] if meaningful_line_break?(condition)

          condition = fold(condition)
          return [keyword, nil] unless Prism.parse("#{CONDITION_PREFIX}#{condition}\nend").success?

          [keyword, condition, predicate]
        end

        def fold(code)
          folded = +""
          code.split("\n").each do |line|
            line = line.strip.delete_suffix("\\").rstrip
            next if line.empty?

            folded << " " unless folded.empty? || folded.end_with?("(", "[") || line.start_with?(")", "]")
            folded << line
          end
          folded
        end

        def meaningful_line_break?(code)
          code.include?("\n") && Prism.lex(code).value.any? do |token,|
            token.type == :NEWLINE || (token.type == :STRING_CONTENT && token.value.include?("\n"))
          end
        end

        # A call or `defined?` without parentheses, which would take an `&&` after it in: `x.is_a?Foo`, `!defined?x`.
        def command?(node)
          return true if node.is_a?(Prism::CallNode) && node.arguments && node.opening_loc.nil? && node.name.match?(/\A\w/)
          return true if node.is_a?(Prism::DefinedNode) && node.lparen_loc.nil?

          node.compact_child_nodes.any? { command?(_1) }
        end
      end

      class SoleNestedConditional < Rule
        include Conditionals

        BRACKETED_OR_QUOTED = /\([^()]*\)|\[[^\[\]]*\]|\{[^{}]*\}|"[^"]*"|'[^']*'/

        def offenses(document, _source)
          enum_for(:each_conditional, document).filter_map do |node, following, children|
            next if branch?(following) || children.size != 1
            next unless (inner = children.first).is_a?(AST::Control) && inner.code.match?(CONDITIONAL)
            # A conditional written on one line holds its own branches.
            next if AST.empty?(inner.children)

            message = "Merge this `#{inner.code[/\w+/]}` into the one around it"
            outer, nested = condition_of(node.code), condition_of(inner.code)
            message += ": `if #{outer} && #{nested}`" if outer && nested
            offense(document, document.line_of(inner), message)
          end
        end

        private

        # As RuboCop writes it: `unless a` reads `!a`, and a condition holding an operator or a call's arguments
        # without parentheses (`fetch :compact, false`), which would take the `&&` in, gets them.
        def condition_of(code)
          keyword, condition, predicate = keyword_and_condition(code)
          return if condition.nil?

          bare = condition
          bare = bare.gsub(BRACKETED_OR_QUOTED, "") while bare.match?(BRACKETED_OR_QUOTED)
          if command?(predicate) || bare.match?(/\s/) || Formatter.compound_condition?(condition.gsub("&.", "."))
            condition = "(#{condition})"
          end
          (keyword == "unless") ? "!#{condition}" : condition
        end
      end

      class NegatedIfElseCondition < Rule
        include Conditionals

        NEGATED = /\A!(?!=)\s*(\S.*)\z/

        def offenses(document, _source)
          enum_for(:each_conditional, document).filter_map do |node, following|
            next unless else?(following)

            keyword, condition = keyword_and_condition(node.code)
            next unless keyword == "if" && (condition = condition&.[](NEGATED, 1))
            next if Formatter.compound_condition?(condition)

            offense(document, document.line_of(node), "Write `if #{condition}` and swap the branches")
          end
        end
      end

      class UnlessElse < Rule
        include Conditionals

        def offenses(document, _source)
          enum_for(:each_conditional, document).filter_map do |node, following|
            next unless else?(following) && node.code.match?(/\A\s*unless\s/)

            offense(document, document.line_of(node), "Write `if` instead of `unless`, and swap the branches")
          end
        end
      end

      class Zwsp < Rule
        INVISIBLE = /[\u200B-\u200D\u2060\uFEFF]/
        # The zero-width joiner of 🐈‍⬛ or 👩🏻‍💻: between two pictographs, after an optional skin tone or emoji style.
        EMOJI_JOINER = /(?<=\p{Extended_Pictographic}|[\u{1F3FB}-\u{1F3FF}]|\uFE0F)\u200D(?=\p{Extended_Pictographic})/

        def offenses(document, source)
          return [] if source.ascii_only? || !source.match?(INVISIBLE)

          each_line(document).filter_map do |line, lineno|
            line = line.delete_prefix("\uFEFF") if lineno == 1
            offense(document, lineno, "Remove the invisible zero-width character") if line.gsub(EMOJI_JOINER, "").match?(INVISIBLE)
          end
        end
      end
    end
  end
end
