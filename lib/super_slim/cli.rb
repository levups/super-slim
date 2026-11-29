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
    TEXT
    SKIPPED_DIRECTORIES = %r{(\A|/)(\.git|node_modules|tmp|vendor)/}
    EX_USAGE = 64
    HELP_OPTIONS = %w[--help -h].freeze
    OPTIONS_BY_COMMAND = {"format" => ["--check"], "fmt" => ["--check"]}.freeze
    OUTPUT_FORMATS = %w[text json github].freeze
    # File names and template text reach the terminal and CI logs, where escapes and a `::` line are commands.
    CONTROL_CHARACTER = /[\x00-\x08\x0a-\x1f\x7f]/
    # What a GitHub workflow command reads as the end of its message, or of one of its properties.
    GITHUB_DATA_ESCAPES = {"%" => "%25", "\r" => "%0D", "\n" => "%0A"}.freeze
    GITHUB_PROPERTY_ESCAPES = GITHUB_DATA_ESCAPES.merge(":" => "%3A", "," => "%2C").freeze

    # The environment says whether the linter runs in GitHub Actions, where it writes annotations by default.
    def initialize(env: ENV)
      @env = env
    end

    def call(arguments)
      return puts(USAGE) || 0 if arguments.first == "help" || arguments.intersect?(HELP_OPTIONS)

      command, *arguments = arguments
      if command == "lint"
        output_format, arguments = extract_output_format(arguments)
        return warn("--format takes one of #{OUTPUT_FORMATS.join(", ")}", USAGE) || EX_USAGE if output_format == false
      end
      unknown_option = (arguments.grep(/\A-/) - OPTIONS_BY_COMMAND.fetch(command, [])).first
      return warn("Unknown option #{unknown_option}", USAGE) || EX_USAGE if unknown_option

      begin
        configuration = Linter.configuration
      rescue Error, Psych::Exception => exception
        return warn(exception.message) || EX_USAGE
      end
      SuperSlim.tailwind_classes = configuration["tailwind_classes"] if configuration.key?("tailwind_classes")
      case command
      when "lint" then lint(arguments, configuration, output_format || ((@env["GITHUB_ACTIONS"] == "true") ? "github" : "text"))
      when "format", "fmt" then format(arguments, configuration["format"] || configuration.fetch("fmt", {}))
      when "version", "--version" then puts(VERSION) || 0
      else warn(USAGE) || EX_USAGE
      end
    end

    private

    # `--format json` or `--format=json`: the format, nil when there is none, false when its value is missing or
    # unknown; then the other arguments.
    def extract_output_format(arguments)
      index = arguments.index { _1 == "--format" || _1.start_with?("--format=") }
      return [nil, arguments] unless index

      arguments = arguments.dup
      option = arguments.delete_at(index)
      value = option.include?("=") ? option.split("=", 2).last : arguments.delete_at(index)
      [OUTPUT_FORMATS.include?(value) && value, arguments]
    end

    def lint(paths, configuration, output_format)
      begin
        linter = Linter.new(configuration.fetch("linters", {}))
      rescue Error => exception
        return warn(exception.message) || EX_USAGE
      end
      offenses = Parallel.map(templates(paths)) do |path|
        linter.call(path, File.read(path))
      # One template that breaks SuperSlim, a bug or a stack too deep, must not hide the offenses of the others.
      rescue StandardError, SystemStackError => exception
        [Linter::Offense.new(path, 0, "Error", "#{exception.class}: #{exception.message.lines.first&.strip}")]
      end.flatten
      case output_format
      when "json" then puts json_report(offenses)
      when "github" then offenses.each { puts github_annotation(_1) }
      else offenses.each { |offense| puts printable("#{offense.path}:#{offense.lineno}: [#{offense.rule}] #{offense.message}") }
      end
      link_rules(offenses) unless output_format == "json"
      offenses.empty? ? 0 : 1
    end

    # On stderr, so that stdout stays one offense per line for the tools that read it.
    def link_rules(offenses)
      $stdout.flush
      reported = offenses.to_set(&:rule)
      Linter::Rules.all.each { |rule| warn("#{rule.rule_name}: #{rule_url(rule.rule_name)}") if reported.include?(rule.rule_name) }
    end

    def rule_url(rule_name)
      "#{Linter::RULES_URL}##{rule_name}" if Linter::Rules.all.any? { _1.rule_name == rule_name }
    end

    def json_report(offenses)
      require "json"
      JSON.generate(offenses.map do |offense|
        {path: offense.path, line: offense.lineno, column: offense.column, rule: offense.rule, message: offense.message,
         url: rule_url(offense.rule)}
      end)
    end

    # https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-commands
    def github_annotation(offense)
      properties = {file: offense.path, line: offense.lineno&.nonzero?, col: offense.column, title: offense.rule}
      properties = properties.filter_map { |name, value| "#{name}=#{github_escape(value.to_s, GITHUB_PROPERTY_ESCAPES)}" if value }
      printable("::error #{properties.join(",")}::#{github_escape(offense.message, GITHUB_DATA_ESCAPES)}")
    end

    def github_escape(text, escapes)
      text.gsub(Regexp.union(escapes.keys), escapes)
    end

    def format(arguments, options)
      check = arguments.delete("--check")
      formatter = Formatter.new(max_line_length: options["max_line_length"], attribute_delimiters: options.fetch("attribute_delimiters", "()"))
      outcomes = Parallel.map(templates(arguments)) do |path|
        source = File.read(path)
        formatted = formatter.call(source)
        next if formatted == source

        replace(path, formatted) unless check
        [:reformatted, path]
      rescue StandardError, SystemStackError => exception
        message = exception.message.lines.first&.strip
        [:refused, "#{path}: #{exception.is_a?(Error) ? message : "#{exception.class}: #{message}"}"]
      end
      outcomes.compact.each { |outcome, text| (outcome == :reformatted) ? puts(printable(text)) : warn(printable(text)) }
      (outcomes.any? { |outcome,| outcome == :refused || (outcome == :reformatted && check) }) ? 1 : 0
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
      text.gsub(CONTROL_CHARACTER) { |character| character.inspect[1...-1] }
    end
  end
end
