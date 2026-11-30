# frozen_string_literal: true
# shareable_constant_value: experimental_everything

require "tempfile"
require_relative "../super_slim"
require_relative "linter"
require_relative "parallel"

module SuperSlim
  class CLI
    USAGE = <<~TEXT
      Usage: super-slim lint [--format text|json|github] [PATH…]   report what breaks the rules of .super-slim.yml
             super-slim format [--check] [PATH…]                   rewrite templates in their canonical layout (alias: fmt)
             super-slim version
      With --stdin PATH in place of paths, lint and format read one template from stdin, PATH naming it.
      Both read the nearest .super-slim.yml from the current directory up, or the file --config PATH names.
    TEXT
    SKIPPED_DIRECTORIES = %r{(\A|/)(\.git|node_modules|tmp|vendor)/}
    EX_USAGE = 64
    HELP_OPTIONS = %w[--help -h].freeze
    OPTIONS_BY_COMMAND = {"format" => ["--check"], "fmt" => ["--check"]}.freeze
    OUTPUT_FORMATS = %w[text json github].freeze
    STDIN_COMMANDS = %w[lint format fmt].freeze
    CONFIG_OPTIONS = %w[--config -c].freeze
    # File names and template text reach the terminal and CI logs, where escapes and a `::` line are commands.
    CONTROL_CHARACTER = /[\x00-\x08\x0a-\x1f\x7f]/
    # What a GitHub workflow command reads as the end of its message, or of one of its properties.
    GITHUB_DATA_ESCAPE_BY_CHARACTER = {"%" => "%25", "\r" => "%0D", "\n" => "%0A"}.freeze
    GITHUB_PROPERTY_ESCAPE_BY_CHARACTER = GITHUB_DATA_ESCAPE_BY_CHARACTER.merge(":" => "%3A", "," => "%2C").freeze
    GITHUB_DATA_SPECIAL = Regexp.union(GITHUB_DATA_ESCAPE_BY_CHARACTER.keys)
    GITHUB_PROPERTY_SPECIAL = Regexp.union(GITHUB_PROPERTY_ESCAPE_BY_CHARACTER.keys)

    # The environment says whether the linter runs in GitHub Actions, where it adds annotations to its text.
    def initialize(environment: ENV)
      @environment = environment
    end

    # An editor replaces its buffer with what `format --stdin` prints: whatever stops it short of writing the template,
    # a refusal, a usage or configuration error or a crash, the template goes back as it came. Not under --check, whose
    # stdout lists paths, nor from a terminal, where reading would wait for the end of input.
    def call(arguments)
      @template_written = false
      @stdin_source = nil
      run(arguments)
    ensure
      give_back_stdin if !@template_written && gives_back_stdin?(arguments)
    end

    private

    def run(arguments)
      return puts(USAGE) || 0 if arguments.first == "help" || arguments.intersect?(HELP_OPTIONS)

      command, *arguments = arguments
      if command == "lint"
        output_format, arguments = extract_output_format(arguments)
        return warn("--format takes one of #{OUTPUT_FORMATS.join(", ")}", USAGE) || EX_USAGE if output_format == false
      end
      if STDIN_COMMANDS.include?(command)
        config_path, arguments = extract_config_path(arguments)
        return warn("--config takes the path of a configuration file", USAGE) || EX_USAGE if config_path == false

        stdin_path, arguments = extract_stdin_path(arguments)
        return warn("--stdin takes the path of the template, and no other path", USAGE) || EX_USAGE if stdin_path == false
      end
      unknown_option = (arguments.grep(/\A-/) - OPTIONS_BY_COMMAND.fetch(command, [])).first
      return warn(printable("Unknown option #{unknown_option}"), USAGE) || EX_USAGE if unknown_option

      begin
        config_path ||= Linter.configuration_path
        configuration = Linter.configuration(path: config_path)
      rescue Error, Psych::Exception, SystemCallError => exception
        return warn(printable(exception.message)) || EX_USAGE
      end
      # include: and exclude: match paths from the directory of the configuration file.
      @root = config_path ? File.dirname(File.expand_path(config_path)) : Dir.pwd
      SuperSlim.tailwind_classes = configuration["tailwind_classes"] if configuration.key?("tailwind_classes")
      case command
      when "lint" then lint(arguments, configuration, output_format ? [output_format] : default_output_formats, stdin_path)
      when "format", "fmt" then format(arguments, configuration["format"] || configuration.fetch("fmt", {}), stdin_path)
      when "version", "--version" then puts(VERSION) || 0
      else warn(USAGE) || EX_USAGE
      end
    end

    # `--format json` or `--format=json`, the last one winning: the format, nil when there is none, false when a value
    # is missing or unknown; then the other arguments.
    def extract_output_format(arguments)
      output_format = nil
      remaining = []
      arguments = arguments.dup
      while (argument = arguments.shift)
        next remaining << argument unless argument == "--format" || argument.start_with?("--format=")

        value = argument.include?("=") ? argument.split("=", 2).last : arguments.shift
        return [false, remaining] unless OUTPUT_FORMATS.include?(value)

        output_format = value
      end
      [output_format, remaining]
    end

    # `--config PATH`, `--config=PATH` or `-c PATH`, the last one winning: PATH, nil without the option, false when
    # PATH is missing or empty; then the other arguments. `--config=` takes a PATH that starts with a dash.
    def extract_config_path(arguments)
      config_path = nil
      remaining = []
      arguments = arguments.dup
      while (argument = arguments.shift)
        if argument.start_with?("--config=")
          value = argument.delete_prefix("--config=")
        elsif CONFIG_OPTIONS.include?(argument)
          value = arguments.shift
          value = nil if value&.start_with?("-")
        else
          next remaining << argument
        end
        return [false, remaining] if value.nil? || value.empty?

        config_path = value
      end
      [config_path, remaining]
    end

    # `--stdin PATH` or `--stdin=PATH`, for an editor's unsaved buffer: PATH, nil without the option, false when PATH
    # is missing or empty, or another path or --stdin is given; then the other arguments. `--stdin=` takes a PATH that
    # starts with a dash.
    def extract_stdin_path(arguments)
      index = arguments.index { _1 == "--stdin" || _1.start_with?("--stdin=") } or return [nil, arguments]
      remaining = arguments.dup
      if remaining[index].include?("=")
        path = remaining.delete_at(index).split("=", 2).last
      else
        _option, path = remaining.slice!(index, 2)
        path = nil if path&.start_with?("-")
      end
      others = remaining.any? { !_1.start_with?("-") || _1 == "--stdin" || _1.start_with?("--stdin=") }
      return [false, remaining] if path.nil? || path.empty? || others

      [path, remaining]
    end

    # In GitHub Actions, annotations follow the text, which the log would otherwise show as bare messages.
    def default_output_formats
      (@environment["GITHUB_ACTIONS"] == "true") ? %w[text github] : %w[text]
    end

    def lint(paths, configuration, output_formats, stdin_path)
      begin
        linter = Linter.new(configuration.fetch("linters", {}), @root)
      rescue Error => exception
        return warn(printable(exception.message)) || EX_USAGE
      end
      offenses = stdin_path ? lint_template(linter, stdin_path, from_stdin: true) : Parallel.map(templates(paths)) { lint_template(linter, _1) }.flatten
      if output_formats == ["json"]
        rule_names = Linter::Rules.all.to_set(&:rule_name)
        puts json_report(offenses, rule_names)
      else
        offenses.each { |offense| puts printable("#{text_path(offense.path)}:#{offense.lineno}: [#{offense.rule}] #{offense.message}") } if output_formats.include?("text")
        offenses.each { puts github_annotation(_1) } if output_formats.include?("github")
        link_rules(offenses)
      end
      offenses.empty? ? 0 : 1
    end

    # One template that breaks SuperSlim, a bug or a stack too deep, must not hide the offenses of the others.
    # A template from stdin is not at its path.
    def lint_template(linter, path, from_stdin: false)
      linter.call(path, from_stdin ? $stdin.read : File.read(path))
    rescue StandardError, SystemStackError => exception
      [Linter::Offense.new(path, 0, "Error", "#{exception.class}: #{exception.message.lines.first&.strip}")]
    end

    # A line that starts with `::`, whatever GitHub counts as spaces before it, is a workflow command:
    # `::stop-commands::` would swallow the annotations. A path that starts with anything unusual gets `./`.
    def text_path(path)
      path.match?(%r{\A[A-Za-z0-9_./-]}) ? path : "./#{path}"
    end

    # On stderr, so that stdout stays one line per offense (and annotation) for the tools that read it.
    def link_rules(offenses)
      $stdout.flush
      reported = offenses.to_set(&:rule)
      Linter::Rules.all.each { |rule| warn("#{rule.rule_name}: #{Linter::RULES_URL}##{rule.rule_name}") if reported.include?(rule.rule_name) }
    end

    # A line 0 (a template that broke the linter) has no line to open: null.
    def json_report(offenses, rule_names)
      require "json"
      # `##[` would read as a GitHub command in a log, see printable: written as a JSON escape instead.
      JSON.generate(offenses.map do |offense|
        {path: offense.path.scrub, line: offense.lineno&.nonzero?, column: offense.column, rule: offense.rule,
         message: offense.message.scrub, url: ("#{Linter::RULES_URL}##{offense.rule}" if rule_names.include?(offense.rule))}
      end).gsub("##[", "#\\u0023[")
    end

    # https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands
    def github_annotation(offense)
      properties = {file: annotation_path(offense.path), line: offense.lineno&.nonzero?, col: offense.column, title: offense.rule}
      properties = properties.filter_map do |name, value|
        "#{name}=#{value.to_s.scrub.gsub(GITHUB_PROPERTY_SPECIAL, GITHUB_PROPERTY_ESCAPE_BY_CHARACTER)}" if value
      end
      printable("::error #{properties.join(",")}::#{offense.message.scrub.gsub(GITHUB_DATA_SPECIAL, GITHUB_DATA_ESCAPE_BY_CHARACTER)}")
    end

    # GitHub places an annotation by its path from the repository's root, which a step's working directory or the
    # `./` of `lint .` would throw off. absolute_path, not expand_path: a template may be named `~draft.slim`.
    # Both sides go through realpath: the working directory is physical, a workspace may go through a symlink.
    def annotation_path(path)
      workspace = @environment["GITHUB_WORKSPACE"]
      unless workspace.nil? || workspace.empty?
        root = File.join(physical_path(workspace), "")
        absolute_path = File.join(physical_path(File.dirname(path)), File.basename(path))
        return absolute_path.delete_prefix(root) if absolute_path.start_with?(root)
      end
      path.delete_prefix("./")
    end

    def physical_path(path)
      File.realpath(path)
    rescue SystemCallError
      File.absolute_path(path)
    end

    def format(arguments, options, stdin_path)
      check = arguments.delete("--check")
      formatter = Formatter.new(max_line_length: options["max_line_length"], attribute_delimiters: options.fetch("attribute_delimiters", "()"))
      return format_stdin(formatter, stdin_path, check) if stdin_path

      outcomes = Parallel.map(templates(arguments)) do |path|
        source = File.read(path)
        formatted = formatter.call(source)
        next if formatted == source

        replace(path, formatted) unless check
        [:reformatted, path]
      rescue StandardError, SystemStackError => exception
        [:refused, refusal(path, exception)]
      end
      outcomes.compact.each { |outcome, text| (outcome == :reformatted) ? puts(printable(text_path(text))) : warn(printable(text_path(text))) }
      (outcomes.any? { |outcome,| outcome == :refused || (outcome == :reformatted && check) }) ? 1 : 0
    end

    # A template the formatter refuses goes back unchanged, from call. With --check, stdout is the path of a template
    # that would change, as for files.
    def format_stdin(formatter, path, check)
      begin
        @stdin_source = $stdin.read
        formatted = formatter.call(@stdin_source)
      rescue StandardError, SystemStackError => exception
        return warn(printable(text_path(refusal(path, exception)))) || 1
      end
      return (formatted == @stdin_source) ? 0 : puts(printable(text_path(path))) || 1 if check

      @template_written = true
      $stdout.write(formatted)
      0
    end

    def gives_back_stdin?(arguments)
      %w[format fmt].include?(arguments.first) && !arguments.include?("--check") && !arguments.intersect?(HELP_OPTIONS) &&
        arguments.any? { _1 == "--stdin" || _1.start_with?("--stdin=") } && !$stdin.tty?
    end

    def give_back_stdin
      $stdout.write(@stdin_source || $stdin.read)
    rescue SystemCallError, IOError
      nil
    end

    def refusal(path, exception)
      message = exception.message.lines.first&.strip
      "#{path}: #{exception.is_a?(Error) ? message : "#{exception.class}: #{message}"}"
    end

    # A template found in a directory is a regular file of its own: a symlink in a checkout could point the
    # formatter at any file the user can write, and a device or a FIFO would never end.
    def templates(paths)
      paths = ["."] if paths.empty?
      paths.flat_map do |path|
        next [path] unless File.directory?(path)

        templates_in(path).filter_map do |template|
          template_path = File.join(path, template)
          template_path if !template.match?(SKIPPED_DIRECTORIES) && File.lstat(template_path).file?
        end
      end.sort
    end

    # A glob of the whole directory would walk the skipped directories too, node_modules first of all.
    def templates_in(directory)
      subdirectories = Dir.children(directory).select do |name|
        !name.start_with?(".") && !"#{name}/".match?(SKIPPED_DIRECTORIES) && File.lstat(File.join(directory, name)).directory?
      end
      Dir.glob("*.slim", base: directory) +
        subdirectories.flat_map { |name| Dir.glob("**/*.slim", base: File.join(directory, name)).map { |template| File.join(name, template) } }
    end

    # Written beside the template then renamed over it, so that a full disk or a kill cannot leave it cut short.
    def replace(path, content)
      Tempfile.create([".super-slim-", ".tmp"], File.dirname(path)) do |file|
        file.write(content)
        file.close
        File.chmod(File.stat(path).mode & 0o7777, file.path)
        File.rename(file.path, path)
      end
    end

    def printable(text)
      # GitHub's runner also reads `##[command]` anywhere in a line: `##[stop-commands]` would swallow the annotations.
      text.scrub.gsub(CONTROL_CHARACTER) { |character| character.inspect[1...-1] }.gsub("##[", "#\\x23[")
    end
  end
end
