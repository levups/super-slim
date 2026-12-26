# frozen_string_literal: true
# shareable_constant_value: experimental_everything

require "pathname"
require "yaml"
require_relative "../super_slim"
# 2026-12: the linter uses the formatter, which Ruby 3.3 can't autoload outside the main Ractor.
require_relative "formatter"

module SuperSlim
  class Linter
    # The column counts from 1. Offenses report lines, not spans: their column is where the line's content starts. The
    # parser's own column for a syntax error is not exact inside an embedded engine's attributes.
    Offense = Data.define(:path, :lineno, :rule, :message, :column) do
      def initialize(path:, lineno:, rule:, message:, column: nil)
        super
      end
    end

    # A form helper that takes a block renders the `form` around it.
    FORM_HELPER = /\A\s*(?:form_with|form_for|form_tag|simple_form_for|button_to)\b/
    # The elements before which the HTML parser closes an open `p`, and those that end a paragraph's reach (its button
    # scope): a `div` inside a `button` stays inside.
    PARAGRAPH_CLOSERS = %w[address article aside blockquote center dd details dialog dir div dl dt fieldset figcaption
      figure footer form h1 h2 h3 h4 h5 h6 header hgroup hr li listing main menu nav ol p plaintext pre search section
      summary table ul xmp].freeze
    PARAGRAPH_BOUNDARIES = %w[button table td th caption object template marquee applet foreignObject desc title mi mo mn ms mtext
      annotation-xml].freeze

    # What the rules ask of a node's ancestors, worked out as the tree is walked: a list of them, copied at each
    # level, made linting quadratic in the depth of the tree.
    Ancestors = Data.define(:last, :control, :located, :inside_svg, :inside_link, :inside_comment, :inside_script,
      :inside_form, :inside_paragraph, :inside_dialog) do
      def self.root = new(nil, nil, nil, false, false, false, false, false, false, false)

      def under(node, line_by_node)
        tag_name = node.name if node.is_a?(AST::Tag)
        Ancestors.new(
          last: node,
          control: node.is_a?(AST::Control) ? node : control,
          located: line_by_node.key?(node) ? node : located,
          inside_svg: inside_svg || tag_name == "svg",
          inside_link: inside_link || tag_name == "a",
          inside_comment: inside_comment || node.is_a?(AST::Comment),
          inside_script: inside_script || tag_name == "script" || (node.is_a?(AST::Embedded) && node.engine == "javascript"),
          # A template's content is parsed apart from the page: a form in it is not nested.
          inside_form: (inside_form && tag_name != "template") || tag_name == "form" || (node.is_a?(AST::Output) && node.code.match?(FORM_HELPER)),
          inside_paragraph: (tag_name == "p") ||
            (inside_paragraph && !PARAGRAPH_BOUNDARIES.include?(tag_name) && !PARAGRAPH_CLOSERS.include?(tag_name)),
          inside_dialog: inside_dialog || tag_name == "dialog"
        )
      end
    end

    # The tree is walked once per template: every rule iterates `visits`, each node with its ancestors.
    Document = Data.define(:path, :lines, :nodes, :outline, :line_by_node, :visits, :tag_visits) do
      # Depth first, children before the next sibling, with a stack of its own: a deep template would exhaust Ruby's.
      def self.visits_of(nodes, line_by_node)
        visits = []
        frames = [[nodes || [], 0, Ancestors.root]]
        until frames.empty?
          frame = frames.last
          siblings, index, ancestors = frame
          next frames.pop if index == siblings.size

          frame[1] += 1
          node = siblings[index]
          next if node == AST::NEWLINE

          visits << [node, ancestors]
          children = children_of(node)
          next if !children || AST.empty?(children)

          frames << [children, 0, ancestors.under(node, line_by_node)]
        end
        visits
      end

      def self.children_of(node)
        case node
        when AST::Tag then node.content
        when AST::Control, AST::Output, AST::TextBlock, AST::Comment, AST::InlineHtml, AST::Embedded then node.children
        end
      end

      def partial?
        File.basename(path.to_s).start_with?("_")
      end

      def xml?
        path.to_s.b.match?(/\.(xml|rss|atom)\.slim\z/n)
      end

      def line_of(node)
        line_by_node[node]
      end

      def each_node(&) = visits.each(&)
      def each_tag(&) = tag_visits.each(&)
    end

    CONFIG_FILE = ".super-slim.yml"
    # Each rule has an entry there, its name as the fragment: `rake docs` writes them.
    RULES_URL = "https://levups.github.io/super-slim/tools.html"
    DISABLE_DIRECTIVE = %r{\A﻿?[[:space:]]*/[[:space:]]*super-slim:disable(?:[[:space:]]+(.*?))?[[:space:]]*\z}
    DIRECTIVE_REASON = /(?:\A|[[:space:],])--(?:[[:space:]]|\z)/
    DisableDirective = Data.define(:lineno, :rule_names, :linenos, :comments_only)
    # The layout rules: what `super-slim format` rewrites.
    LAYOUT_RULE_NAMES = %w[Indentation Tab TrailingWhitespace EmptyLines ControlStatementSpacing RedundantDiv].freeze
    GLOB_OPTIONS = %w[include exclude].freeze
    SETTINGS = %w[linters format fmt tailwind_classes].freeze
    FORMAT_SETTINGS = %w[max_line_length attribute_delimiters].freeze
    # What the default of a rule's option asks of the value that replaces it.
    VALUE_KIND_BY_DEFAULT_CLASS = {
      TrueClass => ["true or false", [TrueClass, FalseClass]],
      FalseClass => ["true or false", [TrueClass, FalseClass]],
      Integer => ["a whole number", [Integer]],
      # Left empty under a preset, `classes:` is nil.
      Hash => ["a mapping", [Hash, NilClass]],
      Array => ["a list", [Array]]
    }.freeze

    # include: and exclude: globs match paths relative to the directory of the configuration file, `directory` without one.
    def self.load(directory = Dir.pwd, path: configuration_path(directory))
      new(configuration(directory, path:).fetch("linters", {}), path ? File.dirname(File.expand_path(path)) : directory)
    end

    # The nearest .super-slim.yml from `directory` up to the root of its repository (the first directory holding a
    # .git), or of the file system outside one: run from app/views, an engine or an editor, it still finds the app's.
    def self.configuration_path(directory = Dir.pwd)
      directory = File.expand_path(directory)
      loop do
        path = File.join(directory, CONFIG_FILE)
        # A broken symlink is found, to be reported, not passed over.
        return path if File.exist?(path) || File.symlink?(path)
        return if File.exist?(File.join(directory, ".git"))

        parent = File.dirname(directory)
        return if parent == directory

        directory = parent
      end
    end

    # `path` names the file the errors quote: as given, or relative to the current directory once found.
    def self.configuration(directory = Dir.pwd, path: configuration_path(directory))
      return check_configuration({}) unless path

      name = File.absolute_path?(path) ? relative_to_current_directory(path) : path
      # A FIFO would never end, and a directory or a broken symlink would fail with a message about something else.
      raise Error, "#{name}: no such file" unless File.exist?(path) || File.symlink?(path)
      raise Error, "#{name}: not a file" unless File.file?(path)

      text = File.binread(path).force_encoding(Encoding::UTF_8).delete_prefix("\uFEFF")
      raise Error, "#{name}: not UTF-8 text" unless text.valid_encoding? && !text.include?("\0")

      begin
        configuration = YAML.safe_load(text, filename: name) || {}
      rescue Psych::Exception => exception
        raise Error, "#{name}: #{exception.message.delete_prefix("(#{name}): ")}"
      end
      check_configuration(configuration, name)
    end

    def self.relative_to_current_directory(path)
      Pathname.new(path).relative_path_from(Dir.pwd).to_s
    rescue ArgumentError # another drive, on Windows
      path
    end
    private_class_method :relative_to_current_directory

    # A value of the wrong shape would fail later, inside a rule or the formatter, on every template and with an error
    # naming none of this file: `max: "120"` compares a number with text.
    def self.check_configuration(configuration, name = CONFIG_FILE)
      raise Error, "expected a mapping of settings" unless configuration.is_a?(Hash)

      check_names(configuration.keys, SETTINGS, "a setting")
      %w[linters format fmt].each do |key|
        raise Error, "`#{key}` must be a mapping" unless configuration.fetch(key, {}).is_a?(Hash)
      end
      raise Error, "`tailwind_classes` must be true or false" unless [true, false, nil].include?(configuration["tailwind_classes"])

      configuration.fetch("linters", {}).each { |rule_name, options| check_rule_options(rule_name, options) }
      configuration.slice("format", "fmt").each { |key, options| check_format_options(key, options) }
      configuration
    rescue Error => exception
      raise Error, "#{name}: #{exception.message}"
    end

    def self.check_rule_options(rule_name, options)
      raise Error, "`linters: #{rule_name}` must be a mapping of options" unless options.is_a?(Hash)

      GLOB_OPTIONS.each do |key|
        globs = Array(options[key])
        raise Error, "`#{rule_name}: #{key}` must be a list of globs" unless globs.all?(String)
      end
      rule_class = Rules.all.find { _1.rule_name == rule_name }
      raise Error, "`#{rule_name.nil? ? "~" : rule_name}` is not a rule of super-slim lint" unless rule_class

      preset_option = (PRESETS.any? { |_preset, options_by_rule| options_by_rule.key?(rule_name) }) ? ["preset"] : []
      check_names(options.keys, rule_class::DEFAULTS.keys.map(&:to_s) + GLOB_OPTIONS + preset_option, "an option of #{rule_name}")
      rule_class::DEFAULTS.each do |key, default|
        next unless options.key?(key.to_s)

        kind, classes = VALUE_KIND_BY_DEFAULT_CLASS.fetch(default.class)
        raise Error, "`#{rule_name}: #{key}` must be #{kind}" unless classes.any? { options[key.to_s].is_a?(_1) }
        # `classes:` and `attributes:` map names to names, or to nothing to drop a preset's entry.
        next unless (mapping = options[key.to_s]).is_a?(Hash)
        next if mapping.all? { |from, to| from.is_a?(String) && (to.nil? || to.is_a?(String)) }

        raise Error, "`#{rule_name}: #{key}` must map names to names"
      end
      return if options["preset"].nil?

      presets = PRESETS.filter_map { |preset, options_by_rule| preset if options_by_rule.key?(rule_name) }
      raise Error, "#{rule_name}: unknown preset `#{options["preset"]}`, use one of: #{presets.join(", ")}" unless presets.include?(options["preset"])
    end
    private_class_method :check_rule_options

    def self.check_format_options(key, options)
      check_names(options.keys, FORMAT_SETTINGS, "a setting of `#{key}`")
      max_line_length = options["max_line_length"]
      wraps_nothing_or_at_a_length = max_line_length.nil? || (max_line_length.is_a?(Integer) && max_line_length.positive?)
      raise Error, "`#{key}: max_line_length` must be a whole number above 0" unless wraps_nothing_or_at_a_length

      delimiters = Formatter::LineWrapper::OPENING_BY_ATTRIBUTE_DELIMITERS.keys
      return if !options.key?("attribute_delimiters") || delimiters.include?(options["attribute_delimiters"])

      raise Error, "`#{key}: attribute_delimiters` must be one of #{delimiters.join(", ")}"
    end
    private_class_method :check_format_options

    # A misspelt name is a setting that does nothing and says nothing: the rule it meant to turn off stays on.
    # YAML reads `~:` and `no:` as nil and false, which a set difference would let through.
    def self.check_names(names, known_names, kind)
      unknown_name = names.find { !known_names.include?(_1) }
      return if unknown_name.nil? && names.none?(nil)

      raise Error, "`#{unknown_name.nil? ? "~" : unknown_name}` is not #{kind}, use one of: #{known_names.join(", ")}"
    end
    private_class_method :check_names

    # include: and exclude: globs match paths relative to `root`, the directory of .super-slim.yml.
    def initialize(options_by_rule_name = {}, root = Dir.pwd)
      @root = File.join(File.expand_path(root), "")
      @physical_root = File.join(physical_path(@root) || @root, "")
      @rules = Rules.all.filter_map do |rule_class|
        options = rule_class::DEFAULTS.merge(options_by_rule_name.fetch(rule_class.rule_name, {}).transform_keys(&:to_sym))
        options = with_preset(rule_class.rule_name, options) if options[:preset]
        rule_class.new(options) if options[:enabled]
      end
    end

    def call(path, source)
      # Templates are UTF-8: a source read as bytes or in another encoding is read again as UTF-8, invalid or not.
      source = source.dup.force_encoding(Encoding::UTF_8) unless source.encoding == Encoding::UTF_8
      parser = Parser.new(file: path, outline: true)
      nodes = parser.call(source)
      visits = Document.visits_of(nodes, parser.line_by_node)
      lines = Parser.split_lines(source)
      document = Document.new(path:, lines:, nodes:, outline: parser.outline, line_by_node: parser.line_by_node,
        visits:, tag_visits: visits.select { |node,| node.is_a?(AST::Tag) })
      relative_path = relative_path(path)
      rules = @rules.select { _1.applies_to?(relative_path) }
      offenses = rules.flat_map { _1.offenses(document, source) }
      directives, directive_offenses = disable_directives(document, source)
      directive_offenses += unused_directive_offenses(path, directives, offenses, rules)
      ranges_by_rule = silenced_ranges_by_rule(directives)
      # The layout rules ask for what `super-slim format` would do, which format off turns down.
      unformatted_linenos = Parser.unformatted_linenos(lines, parser.outline)
      offenses = offenses.reject do |offense|
        (unformatted_linenos.include?(offense.lineno) && LAYOUT_RULE_NAMES.include?(offense.rule)) ||
          covered?(ranges_by_rule[offense.rule], offense.lineno)
      end
      offenses += directive_offenses
      # sort_by is not stable: the index keeps offenses of one line in rule order.
      offenses.each_with_index.sort_by { |offense, index| [offense.lineno.to_i, index] }.map do |offense,|
        offense.lineno&.positive? ? offense.with(column: content_column(lines[offense.lineno - 1], offense.lineno)) : offense
      end
    rescue SyntaxError => exception
      # In bytes: the source may not be valid in its encoding, which is what the error can be about.
      line = source.b.split("\n", -1)[exception.lineno - 1] if exception.lineno&.positive?
      [Offense.new(path, exception.lineno, "Syntax", exception.error, content_column(line, exception.lineno))]
    end

    private

    # Resolved through symlinks, the file's directory when the file itself is not there (a template on stdin).
    def physical_path(path)
      File.realpath(path)
    rescue SystemCallError
      begin
        File.join(File.realpath(File.dirname(path)), File.basename(path))
      rescue SystemCallError
        nil
      end
    end

    # A template outside the configuration's directory, under --config config/super-slim.yml, is `../app/…`. By hand:
    # Pathname#relative_path_from reads a constant no Ractor but the main one can.
    def relative_path(path)
      absolute_path = File.absolute_path(path)
      return absolute_path.delete_prefix(@root) if absolute_path.start_with?(@root)

      # A path that reaches the project through a symlink: compared with both resolved.
      physical_path = physical_path(absolute_path)
      return physical_path.delete_prefix(@physical_root) if physical_path&.start_with?(@physical_root)

      root_parts = @root.split(File::SEPARATOR)
      path_parts = absolute_path.split(File::SEPARATOR)
      return absolute_path unless root_parts.first == path_parts.first # another drive, on Windows

      shared = root_parts.zip(path_parts).take_while { |root_part, path_part| root_part == path_part }.size
      File.join(*[".."] * (root_parts.size - shared), *path_parts.drop(shared))
    end

    BYTE_ORDER_MARK = "\xEF\xBB\xBF".b

    # A blank line, or one past the last, has no content: column 1. The byte order mark that opens a template is no
    # column at all. Counted in bytes, whatever the source's encoding: only ASCII spaces come before the content.
    def content_column(line, lineno)
      return 1 unless line

      line = line.b
      line = line.delete_prefix(BYTE_ORDER_MARK) if lineno == 1
      (line.index(/\S/n) || 0) + 1
    end

    # `/ super-slim:disable Rule, OtherRule -- reason` silences those rules from the line after its own comment, through
    # the comments that follow, to the next structure line and the lines it goes on over, or to the end after comments
    # only. What follows ` -- ` is for the reader. A directive naming no rule, a misspelt one, or with no line after it
    # is reported here; one whose rules find nothing, in unused_directive_offenses.
    def disable_directives(document, source)
      directives = []
      offenses = []
      return [directives, offenses] unless source.include?("super-slim:disable")

      structure_linenos = (1..document.lines.size).select { document.outline[_1]&.kind == :structure }
      comments = comment_lines(document, structure_linenos)
      # For each structure line, the index of the first one from there that is not a comment: one pass from the end.
      code_index_from = Array.new(structure_linenos.size + 1)
      (structure_linenos.size - 1).downto(0) do |index|
        code_index_from[index] = comments[index] ? code_index_from[index + 1] : index
      end
      known_rule_names = Rules.all.map(&:rule_name)
      end_lineno = source.lines.size + 1
      structure_linenos.each_with_index do |lineno, index|
        next unless (directive = document.lines[lineno - 1].match(DISABLE_DIRECTIVE))

        rule_names = directive[1].to_s.split(DIRECTIVE_REASON, 2).first.to_s.scan(/[^[:space:],]+/).uniq
        next offenses << Offense.new(document.path, lineno, "Directive", "Names no rule to silence") if rule_names.empty?

        (rule_names - known_rule_names).each do |rule_name|
          offenses << Offense.new(document.path, lineno, "Directive", "`#{rule_name}` is not a rule of super-slim lint")
        end
        first_lineno = structure_linenos[index + 1]
        # At the end of its block: a line further out is not the one the comment was written above.
        if first_lineno.nil? || depth(document, first_lineno) < depth(document, lineno)
          next offenses << Offense.new(document.path, lineno, "Directive", "No line follows to silence")
        end

        target_index = code_index_from[index + 1]
        # Only comments up to the end of its block, or of the template: the directive reaches those comments.
        if target_index.nil? || depth(document, structure_linenos[target_index]) < depth(document, lineno)
          next_lineno = target_index ? structure_linenos[target_index] : end_lineno
          next directives << DisableDirective.new(lineno, rule_names & known_rule_names, first_lineno...next_lineno, true)
        end

        next_lineno = structure_linenos[target_index + 1] || end_lineno
        directives << DisableDirective.new(lineno, rule_names & known_rule_names, first_lineno...next_lineno, false)
      end
      [directives, offenses]
    end

    # A rule turned off, or whose include: and exclude: leave this template out, may come back: its directive stays
    # unreported. Not one followed by comments only, which is reported for a rule that is off too: it silences
    # nothing, and only a rule that reads comments, such as LineLength, could find something there once back on.
    def unused_directive_offenses(path, directives, offenses, rules)
      return [] if directives.empty?

      active_rule_names = rules.map { _1.class.rule_name }
      linenos_by_rule = offenses.group_by(&:rule).transform_values { |rule_offenses| rule_offenses.filter_map(&:lineno).sort! }
      directives.filter_map do |directive|
        checked = directive.comments_only ? directive.rule_names : directive.rule_names & active_rule_names
        unused = checked.reject do |rule_name|
          directive.linenos.cover?(linenos_by_rule[rule_name]&.bsearch { _1 >= directive.linenos.begin })
        end
        Offense.new(path, directive.lineno, "Directive", "Nothing to silence for #{unused.map { "`#{_1}`" }.join(", ")}") if unused.any?
      end
    end

    # For each structure line, whether it is a comment: a `/` or `/!` line, and the lines nested in one, such as a
    # reason that goes on below its directive. A `/[if IE]` comment holds markup.
    def comment_lines(document, structure_linenos)
      comment_depth = nil
      structure_linenos.map do |lineno|
        line_depth = depth(document, lineno)
        next true if comment_depth && line_depth > comment_depth

        comment_depth = document.lines[lineno - 1].match?(Parser::COMMENT) ? line_depth : nil
        !comment_depth.nil?
      end
    end

    def depth(document, lineno)
      document.outline[lineno]&.depth.to_i
    end

    # Each rule's silenced lines as sorted ranges that don't overlap: a template where every directive reaches the end
    # would otherwise cost its lines times its directives.
    def silenced_ranges_by_rule(directives)
      pairs = directives.flat_map { |directive| directive.rule_names.map { [_1, directive.linenos] } }
      pairs.group_by(&:first).transform_values do |rule_pairs|
        rule_pairs.map(&:last).sort_by(&:begin).each_with_object([]) do |range, merged|
          last = merged.last
          next merged << range unless last && range.begin <= last.end

          merged[-1] = last.begin...[last.end, range.end].max
        end
      end
    end

    def covered?(ranges, lineno)
      return false unless ranges && lineno

      ranges.bsearch { lineno < _1.end }&.cover?(lineno) || false
    end

    # The preset's table goes under the rule's own entries, where `~` drops one of the preset.
    def with_preset(rule_name, options)
      preset_options = PRESETS.dig(options[:preset], rule_name)
      unless preset_options
        presets = PRESETS.filter_map { |preset, options_by_rule| preset if options_by_rule.key?(rule_name) }
        raise Error, "#{rule_name}: unknown preset `#{options[:preset]}`, use one of: #{presets.join(", ")}"
      end

      options.merge(preset_options.to_h { |key, entries| [key, entries.merge(Hash(options[key])).compact] })
    end
  end
end

require_relative "linter/presets"
require_relative "linter/rules"
