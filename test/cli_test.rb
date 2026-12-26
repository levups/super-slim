# frozen_string_literal: true

require "minitest/autorun"
require "stringio"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "super_slim/cli"

class CLITest < Minitest::Test
  # Enough templates to split them between processes.
  TEMPLATE_COUNT = 250

  def test_one_job_checks_files_without_forking
    no_fork = TracePoint.new(:c_call) { |event| flunk "Unexpected worker" if event.method_id == :fork }
    in_templates("ul \n   li Home\n") do
      [%w[lint .], %w[fmt --check .]].each do |arguments|
        expected = run_cli_with_errors(*arguments)
        actual = no_fork.enable { run_cli_with_errors(*arguments, environment: {"SUPER_SLIM_JOBS" => "1"}) }
        assert_equal expected, actual
      end
    end
  end

  def test_invalid_job_limits_leave_files_untouched
    Dir.mktmpdir do |dir|
      path = File.join(dir, "post.slim")
      File.write(path, "ul\n   li Home\n")
      ["", "0", "-1", "two", "2.5"].each do |value|
        status, _, error = run_cli_with_errors("format", path, environment: {"SUPER_SLIM_JOBS" => value})
        assert_equal SuperSlim::CLI::EX_USAGE, status
        assert_includes error, "SUPER_SLIM_JOBS"
        assert_equal "ul\n   li Home\n", File.read(path)
      end
    end
  end

  def test_an_invalid_job_limit_does_not_hide_the_usage
    [[], ["bogus"]].each do |arguments|
      expected = run_cli_with_errors(*arguments)
      assert_includes expected.last, "Usage:"
      assert_equal expected, run_cli_with_errors(*arguments, environment: {"SUPER_SLIM_JOBS" => "two"})
    end
  end

  def test_stdin_ignores_the_job_limit
    assert_equal [0, "ul\n  li Home\n"], run_cli("format", "--stdin", "post.slim",
      stdin: "ul\n   li Home\n", environment: {"SUPER_SLIM_JOBS" => "0"})
  end

  def test_lint_reports_offenses_in_template_order_with_its_exit_status
    in_templates("p Hello \n") do
      status, output = run_cli("lint", ".")

      assert_equal 1, status
      expected = (1..TEMPLATE_COUNT).map { "./#{template_name(_1)}:1: [TrailingWhitespace] Trailing whitespace renders: write it with `'` or `>` instead" }
      assert_equal expected, output.lines(chomp: true)
    end
  end

  def test_lint_links_each_rule_it_reports_to_its_entry_on_the_website_on_stderr
    in_templates("ul \n  li Home\n") do
      File.write(template_name(1), "/ super-slim:disable Nothing\np Hello \n")

      _, _, errors = run_cli_with_errors("lint", ".")

      url = "https://levups.github.io/super-slim/tools.html"
      assert_equal ["TrailingWhitespace: #{url}#TrailingWhitespace"], errors.lines(chomp: true)
    end
  end

  def test_lint_passes_clean_templates
    in_templates("p Hello\n") { assert_equal [0, ""], run_cli("lint", ".") }
  end

  def test_lint_reports_offenses_as_json_with_their_column_and_link
    in_templates("p Hello\n") do
      File.write(template_name(1), "ul\n  li Home \n")

      [["--format", "json"], ["--format=json"], ["--format", "text", "--format", "json"]].each do |option|
        status, output, errors = run_cli_with_errors("lint", *option, ".")

        assert_equal 1, status
        assert_equal "", errors
        expected = {"path" => "./#{template_name(1)}", "line" => 2, "column" => 3, "rule" => "TrailingWhitespace",
                    "url" => "https://levups.github.io/super-slim/tools.html#TrailingWhitespace"}
        assert_equal [expected], JSON.parse(output).map { _1.except("message") }
      end
    end
  end

  def test_lint_adds_github_annotations_to_its_text_in_github_actions
    in_templates("p Hello\n") do
      File.write(template_name(1), "ul\n  li Home \n")
      message = "Trailing whitespace renders: write it with `'` or `>` instead"
      text = "./#{template_name(1)}:2: [TrailingWhitespace] #{message}\n"
      annotation = "::error file=#{template_name(1)},line=2,col=3,title=TrailingWhitespace::#{message}\n"

      assert_equal [1, text + annotation], run_cli("lint", ".", environment: {"GITHUB_ACTIONS" => "true"})
      assert_equal [1, annotation], run_cli("lint", "--format", "github", ".")
      assert_equal [1, text], run_cli("lint", "--format", "text", ".", environment: {"GITHUB_ACTIONS" => "true"})
    end
  end

  def test_github_annotations_name_the_file_from_the_repository_root
    in_templates("p Hello\n") do
      File.write(template_name(1), "p Hello \n")
      environment = {"GITHUB_WORKSPACE" => File.dirname(Dir.pwd)}

      _, output = run_cli("lint", "--format", "github", ".", environment:)

      assert_includes output, "::error file=#{File.basename(Dir.pwd)}/#{template_name(1)},line=1,"
    end
  end

  def test_github_annotations_name_the_file_from_a_workspace_reached_through_a_symlink
    in_templates("p Hello\n") do
      FileUtils.mkdir("app")
      File.write("app/card.slim", "p Hello \n")
      Dir.mktmpdir do |links|
        workspace = File.join(links, "workspace")
        File.symlink(Dir.pwd, workspace)

        Dir.chdir("app") do
          _, output = run_cli("lint", "--format", "github", "card.slim", environment: {"GITHUB_WORKSPACE" => workspace})

          assert_includes output, "::error file=app/card.slim,line=1,"
        end
      end
    end
  end

  def test_no_output_line_carries_a_github_command_from_a_template
    in_templates("p Hello\n") do
      File.write(template_name(1), "/ super-slim:disable ##[stop-commands]token\np Hello\n")

      [["--format", "text"], ["--format", "github"], ["--format", "json"]].each do |option|
        _, output = run_cli("lint", *option, ".")

        refute_includes output, "##[", option.join(" ")
        assert_includes output, "stop-commands", option.join(" ")
      end
      assert_equal "##[stop-commands]token", JSON.parse(run_cli("lint", "--format", "json", ".").last).first["message"][/##\[[^\s`]+/]
    end
  end

  def test_format_names_templates_whose_path_reads_as_a_workflow_command
    in_templates("p Hello\n") do
      FileUtils.mkdir("::stop-commands::x")
      File.write("::stop-commands::x/a.slim", "ul\n   li Home\n")

      assert_equal [1, "./::stop-commands::x/a.slim\n"], run_cli("format", "--check", "::stop-commands::x/a.slim")
    end
  end

  def test_lint_names_templates_whose_path_reads_as_a_home_directory_or_a_workflow_command
    in_templates("p Hello\n") do
      FileUtils.mkdir("::stop-commands::x")
      ["~draft.slim", "::stop-commands::x/a.slim"].each { File.write(_1, "p Hello \n") }

      status, output = run_cli("lint", "~draft.slim", "::stop-commands::x/a.slim", environment: {"GITHUB_ACTIONS" => "true", "GITHUB_WORKSPACE" => Dir.pwd})

      assert_equal 1, status
      expected = ["./::stop-commands::x/a.slim:1:", "./~draft.slim:1:", "::error file=%3A%3Astop-commands%3A%3Ax/a.slim,line=1,", "::error file=~draft.slim,line=1,"]
      assert_equal expected, output.lines.map { |line| expected.find { line.start_with?(_1) } }
    end
  end

  def test_lint_keeps_a_path_with_spaces_before_colons_from_reading_as_a_workflow_command
    assert_equal "./ ::stop-commands::x.slim", SuperSlim::CLI.new(environment: {}).send(:text_path, " ::stop-commands::x.slim")
  end

  def test_github_annotations_escape_what_would_end_a_property_or_the_message
    offense = SuperSlim::Linter::Offense.new("a,b:c.slim", 0, "Error", "50% done\r\nnext")

    annotation = SuperSlim::CLI.new(environment: {}).send(:github_annotation, offense)

    assert_equal "::error file=a%2Cb%3Ac.slim,title=Error::50%25 done%0D%0Anext", annotation
  end

  def test_lint_gives_every_offense_the_column_where_its_line_starts
    in_templates("p Hello\n") do
      File.write(template_name(1), "div\n  markdown(=b): Hello world and more text here\n")
      File.write(template_name(2), "﻿  p Hello \n")
      report = JSON.parse(run_cli("lint", "--format", "json", ".").last)

      expected = [{"line" => 2, "column" => 3, "rule" => "Syntax"}, {"line" => 1, "column" => 3, "rule" => "TrailingWhitespace"}]
      assert_equal expected, report.map { _1.slice("line", "column", "rule") }.reject { _1["rule"] == "Indentation" }
    end
  end

  def test_lint_refuses_an_unknown_or_missing_format
    in_templates("p Hello\n") do
      [["--format", "xml"], ["--format"], ["--format="]].each do |option|
        status, _, errors = run_cli_with_errors("lint", ".", *option)

        assert_equal SuperSlim::CLI::EX_USAGE, status, option.join(" ")
        assert_match "--format takes one of text, json, github", errors
      end
    end
  end

  def test_lint_reads_a_template_from_stdin_under_the_path_it_is_given
    in_templates("p Hello\n") do |directory|
      File.write(".super-slim.yml", "linters:\n  TrailingWhitespace:\n    exclude: [\"admin/**/*\"]\n")

      assert_equal [1, "app/views/unsaved.html.slim:1: [TrailingWhitespace] Trailing whitespace renders: write it with `'` or `>` instead\n"],
        run_cli("lint", "--stdin", "app/views/unsaved.html.slim", stdin: "p Hello \n")
      assert_equal [0, ""], run_cli("lint", "--stdin", "admin/unsaved.html.slim", stdin: "p Hello \n")
      assert_equal "app/views/unsaved.html.slim", JSON.parse(run_cli("lint", "--stdin", "app/views/unsaved.html.slim", "--format", "json", stdin: "p Hello \n").last).first["path"]
      refute_path_exists File.join(directory, "app")
    end
  end

  def test_fmt_reads_a_template_from_stdin_and_writes_it_formatted_to_stdout
    in_templates("p Hello\n") do
      assert_equal [0, "ul\n  li Home\n"], run_cli("format", "--stdin", "unsaved.html.slim", stdin: "ul\n   li Home\n")
      assert_equal [0, "ul\n  li Home\n"], run_cli("fmt", "--stdin", "unsaved.html.slim", stdin: "ul\n  li Home\n")
      assert_equal [1, "unsaved.html.slim\n"], run_cli("format", "--check", "--stdin", "unsaved.html.slim", stdin: "ul\n   li Home\n")
      assert_equal [0, ""], run_cli("format", "--stdin", "unsaved.html.slim", "--check", stdin: "ul\n  li Home\n")
    end
  end

  def test_fmt_from_stdin_gives_back_a_template_it_refuses_unchanged
    in_templates("p Hello\n") do
      status, output, errors = run_cli_with_errors("format", "--stdin", "unsaved.html.slim", stdin: "p(class=\"a\"\n")

      assert_equal [1, "p(class=\"a\"\n"], [status, output]
      assert_match(/\Aunsaved\.html\.slim: .+\n\z/, errors)
    end
  end

  def test_fmt_from_stdin_gives_back_the_template_when_it_stops_early
    in_templates("p Hello\n") do
      File.write(".super-slim.yml", "format:\n  max_line_length: \"120\"\n")

      assert_equal [SuperSlim::CLI::EX_USAGE, "ul\n   li Home\n"], run_cli("format", "--stdin", "unsaved.html.slim", stdin: "ul\n   li Home\n")
      assert_equal [SuperSlim::CLI::EX_USAGE, "ul\n   li Home\n"], run_cli("fmt", "--stdin", stdin: "ul\n   li Home\n")
      assert_equal [SuperSlim::CLI::EX_USAGE, ""], run_cli("format", "--check", "--stdin", "unsaved.html.slim", stdin: "ul\n   li Home\n")
      File.delete(".super-slim.yml")
      Dir.mkdir(".super-slim.yml")
      assert_equal [SuperSlim::CLI::EX_USAGE, "ul\n   li Home\n"], run_cli("format", "--stdin", "unsaved.html.slim", stdin: "ul\n   li Home\n")
    end
  end

  def test_fmt_check_from_stdin_does_not_print_a_template_it_refuses
    in_templates("p Hello\n") do
      assert_equal [1, ""], run_cli("format", "--check", "--stdin", "unsaved.html.slim", stdin: "p(class=\"a\"\n")
    end
  end

  def test_stdin_path_may_follow_an_equals_sign_and_start_with_a_dash
    in_templates("p Hello\n") do
      assert_equal [1, "-draft.html.slim:1: [TrailingWhitespace] Trailing whitespace renders: write it with `'` or `>` instead\n"],
        run_cli("lint", "--stdin=-draft.html.slim", stdin: "p Hello \n")
    end
  end

  def test_include_and_exclude_match_a_views_directory_linked_from_outside_the_project
    Dir.mktmpdir do |directory|
      project, shared = File.join(directory, "project"), File.join(directory, "shared")
      FileUtils.mkdir_p([File.join(project, "app/views"), shared])
      File.write(File.join(shared, "_card.html.slim"), "p Hello \n")
      File.symlink(shared, File.join(project, "app/views/shared"))
      File.write(File.join(project, ".super-slim.yml"), "linters:\n  TrailingWhitespace:\n    exclude: [\"app/views/shared/**/*\"]\n")
      Dir.chdir(project) do
        assert_equal [0, ""], run_cli("lint", "app/views/shared/_card.html.slim")
        assert_equal [0, ""], run_cli("lint", "--stdin", "app/views/shared/_card.html.slim", stdin: "p Hello \n")
      end
    end
  end

  def test_stdin_takes_one_path_and_no_other
    {
      %w[lint --stdin] => "--stdin takes the path of the template",
      ["lint", "--stdin", ""] => "--stdin takes the path of the template",
      %w[lint --stdin=] => "--stdin takes the path of the template",
      %w[format --stdin --check a.slim] => "--stdin takes the path of the template",
      %w[lint --stdin a.slim b.slim] => "--stdin reads one template: b.slim is a path too",
      %w[format b.slim --stdin a.slim] => "--stdin reads one template: b.slim is a path too",
      %w[lint --stdin a.slim -- b.slim] => "--stdin reads one template: b.slim is a path too",
      %w[lint --stdin a.slim --stdin=b.slim] => "--stdin is given twice"
    }.each do |arguments, message|
      status, output, errors = run_cli_with_errors(*arguments, stdin: "p Hello\n")

      assert_equal [SuperSlim::CLI::EX_USAGE, (arguments == %w[format b.slim --stdin a.slim]) ? "p Hello\n" : ""], [status, output], arguments.join(" ")
      assert_equal message, errors.lines.first.chomp, arguments.join(" ")
    end
  end

  def test_help_with_stdin_goes_to_stderr_and_gives_the_template_back
    assert_equal [0, "p Hello\n", SuperSlim::CLI::USAGE], run_cli_with_errors("format", "--stdin", "a.slim", "-h", stdin: "p Hello\n")
    assert_equal [0, "", SuperSlim::CLI::USAGE], run_cli_with_errors("lint", "--stdin", "a.slim", "--help", stdin: "p Hello\n")
  end

  def test_lint_stdin_drains_what_it_did_not_read
    stdin = StringIO.new("p Hello\n")
    original_stdin, original_stderr = $stdin, $stderr
    $stdin, $stderr = stdin, StringIO.new
    assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new(environment: {}).call(%w[lint --stdin a.slim --nope])
    assert_predicate stdin, :eof?
  ensure
    $stdin, $stderr = original_stdin, original_stderr
  end

  def test_stdin_refuses_a_terminal
    original_stdin = $stdin
    $stdin = StringIO.new("p Hello\n")
    def $stdin.tty? = true
    assert_output("", /\A--stdin reads a template piped to it, not typed in a terminal\n/) do
      assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new(environment: {}).call(%w[format --stdin a.slim])
    end
  ensure
    $stdin = original_stdin
  end

  def test_double_dash_ends_the_options
    in_templates("p Hello\n") do
      File.write("-x.slim", "p Hello \n")
      status, output = run_cli("lint", "--", "-x.slim")

      assert_equal 1, status
      assert_match(/\A-x\.slim:1: \[TrailingWhitespace\]/, output)
      File.write("-y.slim", "ul\n   li Home\n")
      assert_equal [1, "-y.slim\n"], run_cli("format", "--check", "--", "-y.slim")
    end
  end

  def test_version_needs_no_configuration
    in_templates("p Hello\n") do
      File.write(".super-slim.yml", "linters: 5\n")

      assert_equal [0, "#{SuperSlim::VERSION}\n"], run_cli("version")
    end
  end

  def test_errors_reach_stderr_under_w0
    in_templates("p Hello\n") do
      File.write(".super-slim.yml", "linters: 5\n")
      output, status = Open3.capture2e({"RUBYOPT" => "-W0"}, RbConfig.ruby, "-I", File.expand_path("../lib", __dir__),
        File.expand_path("../exe/super-slim", __dir__), "lint")

      assert_equal [64, ".super-slim.yml: `linters` must be a mapping\n"], [status.exitstatus, output]
    end
  end

  # DetailsSummary's message is not ASCII: it meets the path in every output.
  def test_paths_that_are_not_utf8_or_read_under_the_c_locale
    in_templates("p Hello\n") do
      FileUtils.mkdir_p("é")
      begin
        File.write("é/caf\xE9.slim".b, "details\n  p Hi\n")
      rescue Errno::EILSEQ
        skip "this filesystem refuses file names that are not UTF-8 (APFS)"
      end
      File.write("é/café.slim", "details\n  p Hi\n")
      [{"LC_ALL" => "C", "LANG" => "C"}, {"LC_ALL" => "C.UTF-8"}].each do |locale|
        %w[text json github].each do |output_format|
          output, status = Open3.capture2e(locale, RbConfig.ruby, "-I", File.expand_path("../lib", __dir__),
            File.expand_path("../exe/super-slim", __dir__), "lint", "--format", output_format, "é")

          assert_equal 1, status.exitstatus, "#{locale} #{output_format}: #{output}"
          assert_equal 2, output.force_encoding(Encoding::UTF_8).scrub.scan("Give `details`").size, "#{locale} #{output_format}: #{output}"
        end
      end
      assert_equal 1, run_cli("lint", ".").first
    end
  end

  # Root reads every directory: Dir.children is made to refuse instead.
  def test_unreadable_directories_are_reported_and_fail
    in_templates("p Hello\n") do
      FileUtils.mkdir_p("locked/deeper")
      children = Dir.method(:children)
      Dir.define_singleton_method(:children) { |directory| directory.end_with?("locked") ? raise(Errno::EACCES, directory) : children.call(directory) }
      status, _, errors = run_cli_with_errors("lint", ".")

      assert_equal 1, status
      assert_equal "./locked: Permission denied\n", errors
      assert_equal [1, "", "locked: Permission denied\n"], run_cli_with_errors("format", "--check", "locked")
    ensure
      Dir.define_singleton_method(:children, children)
    end
  end

  def test_an_entry_that_cannot_be_read_while_walking_is_reported
    in_templates("p Hello\n") do
      File.write("gone.slim", "p Hello\n")
      lstat = File.method(:lstat)
      File.define_singleton_method(:lstat) { |path| path.end_with?("gone.slim") ? raise(Errno::ENOENT, path) : lstat.call(path) }
      status, _, errors = run_cli_with_errors("lint", ".")

      assert_equal [1, "./gone.slim: No such file or directory\n"], [status, errors]
    ensure
      File.define_singleton_method(:lstat, lstat)
    end
  end

  def test_configuration_names_that_yaml_reads_as_nil_or_false_and_mappings_of_other_things
    {
      "~:\n  x: 1\n" => ".super-slim.yml: `~` is not a setting",
      "no: 1\n" => ".super-slim.yml: `false` is not a setting",
      "linters:\n  LineLength:\n    ~: 1\n" => ".super-slim.yml: `~` is not an option of LineLength",
      "linters:\n  DeprecatedClasses:\n    classes:\n      1: x\n" => ".super-slim.yml: `DeprecatedClasses: classes` must map names to names",
      "linters:\n  DeprecatedAttributes:\n    attributes:\n      data-x: [a]\n" => ".super-slim.yml: `DeprecatedAttributes: attributes` must map names to names"
    }.each do |configuration, message|
      in_templates("p Hello\n") do
        File.write(".super-slim.yml", configuration)
        status, _, errors = run_cli_with_errors("lint", ".")

        assert_equal SuperSlim::CLI::EX_USAGE, status, configuration
        assert_equal message, errors[0, message.size], configuration
      end
    end
  end

  def test_a_configuration_that_is_no_utf8_text_or_no_file
    in_templates("p Hello\n") do
      File.binwrite(".super-slim.yml", "\xFF\xFEl\x00i\x00".b)
      assert_equal [SuperSlim::CLI::EX_USAGE, "", ".super-slim.yml: not UTF-8 text\n"], run_cli_with_errors("lint", ".")

      assert_equal [SuperSlim::CLI::EX_USAGE, "", "missing.yml: no such file\n"], run_cli_with_errors("lint", "--config", "missing.yml", ".")

      File.delete(".super-slim.yml")
      File.symlink("missing.yml", ".super-slim.yml")
      assert_equal [SuperSlim::CLI::EX_USAGE, "", ".super-slim.yml: not a file\n"], run_cli_with_errors("lint", ".")

      File.delete(".super-slim.yml")
      File.mkfifo(".super-slim.yml")
      assert_equal [SuperSlim::CLI::EX_USAGE, "", ".super-slim.yml: not a file\n"], run_cli_with_errors("lint", ".")

      File.delete(".super-slim.yml")
      File.write(".super-slim.yml", "\uFEFFlinters:\n  LineLength:\n    max: 3\n")
      assert_equal 1, run_cli("lint", ".").first
    end
  end

  def test_include_and_exclude_follow_a_path_that_reaches_the_project_through_a_symlink
    in_templates("p Hello\n") do |directory|
      File.write(".super-slim.yml", "linters:\n  TrailingWhitespace:\n    exclude: [\"mailers/**/*\"]\n")
      FileUtils.mkdir_p("mailers")
      File.write("mailers/welcome.slim", "p Hello \n")
      Dir.mktmpdir do |links|
        File.symlink(directory, File.join(links, "project"))

        assert_equal [0, ""], run_cli("lint", File.join(links, "project", "mailers", "welcome.slim"))
      end
    end
  end

  def test_github_annotations_name_a_templates_directory_symlinked_out_of_the_workspace
    in_templates("p Hello\n") do |directory|
      Dir.mktmpdir do |outside|
        File.write(File.join(outside, "card.slim"), "p Hello \n")
        File.symlink(outside, File.join(directory, "shared"))
        _, output = run_cli("lint", "--format", "github", "shared/card.slim", environment: {"GITHUB_WORKSPACE" => directory})

        assert_includes output, "::error file=shared/card.slim,line=1,"
      end
    end
  end

  def test_printable_escapes_c1_controls_bidi_overrides_and_backslashes
    cli = SuperSlim::CLI.new(environment: {})
    assert_equal "a\\u0085b\\u202Ec\\\\d", cli.send(:printable, "a\u0085b\u202Ec\\d")
    assert_equal "caf\uFFFD", cli.send(:printable, "caf\xE9".b)
  end

  def test_fmt_check_lists_templates_to_reformat_without_writing_them
    in_templates("ul\n   li Home\n") do |directory|
      status, output = run_cli("format", "--check", ".")

      assert_equal 1, status
      assert_equal TEMPLATE_COUNT, output.lines.size
      assert_equal "ul\n   li Home\n", File.read(File.join(directory, template_name(1)))
    end
  end

  def test_fmt_rewrites_templates_then_finds_nothing_left
    in_templates("ul\n   li Home\n") do |directory|
      assert_equal 0, run_cli("format", ".").first
      assert_equal "ul\n  li Home\n", File.read(File.join(directory, template_name(TEMPLATE_COUNT)))
      assert_equal [0, ""], run_cli("format", "--check", ".")
    end
  end

  # A generator's template in lib/templates neither fails the run nor gets rewritten, even one Slim can't read.
  def test_fmt_leaves_generator_templates_with_erb_lines_alone
    source = "<% if post.published? -%>\n  div\n<% if post.image? -%>\n    = image_tag post.image\n  p = post.title\n<% end -%>\n<% end -%>\n"

    in_templates(source) do |directory|
      assert_equal [0, "", ""], run_cli_with_errors("format", "--check", ".")
      assert_equal [0, "", ""], run_cli_with_errors("format", ".")
      assert_equal source, File.read(File.join(directory, template_name(1)))
      assert_equal [0, source], run_cli("format", "--stdin", "_form.html.slim", stdin: source)
    end
  end

  def test_fmt_wraps_lines_longer_than_the_configured_length
    in_templates(%(a.btn href="/posts/1" data-turbo="false" Edit\n)) do |directory|
      File.write(".super-slim.yml", "format:\n  max_line_length: 30\n  attribute_delimiters: \"{}\"\n")

      assert_equal 0, run_cli("format", ".").first
      assert_equal %(a.btn {\n  href="/posts/1"\n  data-turbo="false"\n} Edit\n), File.read(File.join(directory, template_name(1)))
    end
  end

  def test_fmt_and_its_configuration_key_still_format
    in_templates(%(a.btn href="/posts/1" data-turbo="false" Edit\n)) do |directory|
      File.write(".super-slim.yml", "fmt:\n  max_line_length: 30\n")

      assert_equal 0, run_cli("fmt", ".").first
      assert_equal %(a.btn(\n  href="/posts/1"\n  data-turbo="false"\n) Edit\n), File.read(File.join(directory, template_name(1)))
    end
  end

  def test_help_prints_the_usage_and_succeeds
    [["--help"], ["-h"], ["help"], ["fmt", "--help"], ["lint", "-h", "app"]].each do |arguments|
      assert_equal [0, SuperSlim::CLI::USAGE], run_cli(*arguments), arguments.join(" ")
    end
  end

  def test_unknown_options_fail_with_the_usage
    assert_output("", "Unknown option --chek\n#{SuperSlim::CLI::USAGE}") do
      assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["format", "--chek", "."])
    end
    assert_output("", /Unknown option --check/) { SuperSlim::CLI.new.call(["lint", "--check"]) }
  end

  def test_an_unknown_preset_fails_with_a_usage_error
    in_templates("p Hello\n") do |directory|
      File.write(File.join(directory, ".super-slim.yml"), "linters:\n  DeprecatedClasses:\n    preset: bootstrap4\n")

      assert_output("", ".super-slim.yml: DeprecatedClasses: unknown preset `bootstrap4`, use one of: bootstrap5\n") do
        assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["lint", "."])
      end
      assert_output("", /unknown preset/) { assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["format", "--check", "."]) }
    end
  end

  def test_a_configuration_of_the_wrong_shape_fails_with_a_usage_error
    {
      "linters: 5\n" => ".super-slim.yml: `linters` must be a mapping",
      "linters:\n  LineLength:\n    include: 3\n" => ".super-slim.yml: `LineLength: include` must be a list of globs",
      "linters:\n  LineLength:\n    max: \"120\"\n" => ".super-slim.yml: `LineLength: max` must be a whole number",
      "linters:\n  LineLength:\n    enabled: \"false\"\n" => ".super-slim.yml: `LineLength: enabled` must be true or false",
      "linters:\n  DeprecatedClasses:\n    classes: [close]\n" => ".super-slim.yml: `DeprecatedClasses: classes` must be a mapping",
      "linters:\n  EmbeddedEngines:\n    forbidden_engines: css\n" => ".super-slim.yml: `EmbeddedEngines: forbidden_engines` must be a list",
      "format:\n  max_line_length: \"120\"\n" => ".super-slim.yml: `format: max_line_length` must be a whole number above 0",
      "fmt:\n  max_line_length: 0\n" => ".super-slim.yml: `fmt: max_line_length` must be a whole number above 0",
      "format:\n  attribute_delimiters: \"<>\"\n" => ".super-slim.yml: `format: attribute_delimiters` must be one of (), [], {}",
      "tailwind_classes: maybe\n" => ".super-slim.yml: `tailwind_classes` must be true or false",
      "x: !ruby/object:Object {}\n" => ".super-slim.yml: Tried to load unspecified class: Object",
      "linters: [\n" => ".super-slim.yml: did not find expected node content while parsing a flow node at line 2 column 1"
    }.each do |configuration, message|
      in_templates("p Hello\n") do |directory|
        File.write(File.join(directory, ".super-slim.yml"), configuration)

        assert_output("", "#{message}\n") { assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["lint", "."]) }
      end
    end
  end

  def test_a_name_the_configuration_misspells_fails_with_a_usage_error
    {
      "linters:\n  LineLenght:\n    max: 150\n" => "`LineLenght` is not a rule of super-slim lint",
      "linters:\n  LineLength:\n    maximum: 150\n" => "`maximum` is not an option of LineLength, use one of: enabled, max, include, exclude",
      "linters:\n  LineLength:\n    preset: bootstrap5\n" => "`preset` is not an option of LineLength, use one of: enabled, max, include, exclude",
      "formatter:\n  max_line_length: 120\n" => "`formatter` is not a setting, use one of: linters, format, fmt, tailwind_classes",
      "format:\n  line_length: 120\n" => "`line_length` is not a setting of `format`, use one of: max_line_length, attribute_delimiters"
    }.each do |configuration, message|
      in_templates("p Hello\n") do |directory|
        File.write(File.join(directory, ".super-slim.yml"), configuration)

        assert_output("", ".super-slim.yml: #{message}\n") { assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["lint", "."]) }
      end
    end
  end

  def test_a_configuration_error_keeps_the_names_it_quotes_out_of_github_commands
    {
      "linters:\n  \"Rule\\n::stop-commands::token\":\n    enabled: true\n" => "`Rule\\n::stop-commands::token` is not a rule",
      "\"##[stop-commands]token\": true\n" => "`#\\x23[stop-commands]token` is not a setting",
      "linters:\n  DeprecatedClasses:\n    preset: \"x\\n::stop-commands::token\"\n" => "unknown preset `x\\n::stop-commands::token`"
    }.each do |configuration, message|
      in_templates("p Hello\n") do |directory|
        File.write(File.join(directory, ".super-slim.yml"), configuration)
        status, stdout, stderr = run_cli_with_errors("lint", ".")

        assert_equal [SuperSlim::CLI::EX_USAGE, ""], [status, stdout]
        assert_includes stderr, message
        assert_equal 1, stderr.lines.size, stderr
      end
    end
  end

  def test_an_unknown_option_or_an_unreadable_configuration_stays_out_of_github_commands
    in_templates("p Hello\n") do |directory|
      status, _, errors = run_cli_with_errors("lint", "--x\n::stop-commands::token")

      assert_equal SuperSlim::CLI::EX_USAGE, status
      assert_equal "Unknown option --x\\n::stop-commands::token", errors.lines(chomp: true).first
      refute(errors.lines.any? { _1.start_with?("::") }, errors)

      Dir.mkdir(File.join(directory, ".super-slim.yml"))
      status, _, errors = run_cli_with_errors("lint", ".")

      assert_equal SuperSlim::CLI::EX_USAGE, status
      assert_equal 1, errors.lines.size, errors
      assert_includes errors, ".super-slim.yml"
    end
  end

  def test_a_preset_table_and_a_line_length_left_empty_are_no_error
    in_templates("p Hello\n") do |directory|
      File.write(File.join(directory, ".super-slim.yml"), "linters:\n  DeprecatedAttributes:\n    preset: bootstrap5\n    attributes:\nformat:\n  max_line_length:\n")

      assert_equal [0, ""], run_cli("lint", ".")
      assert_equal [0, ""], run_cli("format", "--check", ".")
    end
  end

  def test_include_and_exclude_globs_match_paths_from_the_configuration_directory
    in_templates("p style=\"color: red\" Hello\n") do |directory|
      FileUtils.mkdir_p(File.join(directory, "mailers"))
      File.write(File.join(directory, "mailers", "welcome.html.slim"), "p style=\"color: red\" Hello\n")
      File.write(File.join(directory, ".super-slim.yml"), <<~YAML)
        linters:
          InlineStyles:
            enabled: true
            include: ["**/*.slim"]
            exclude: ["mailers/**/*"]
      YAML
      status, output = run_cli("lint", ".")

      assert_equal 1, status
      assert_equal TEMPLATE_COUNT, output.lines.size
      refute_includes output, "mailers"
    end
  end

  def test_the_nearest_configuration_up_from_the_current_directory_applies_from_its_own_directory
    in_project do |project|
      File.write(".super-slim.yml", "linters:\n  InlineStyles:\n    enabled: true\n    exclude: [\"app/views/mailers/**/*\"]\n")
      Dir.chdir("app/views") do
        assert_equal [1, "./posts/show.html.slim:1: [InlineStyles] #{inline_styles_message}\n"], run_cli("lint", ".")
        assert_equal [1, "posts/show.html.slim:1: [InlineStyles] #{inline_styles_message}\n"], run_cli("lint", "--stdin", "posts/show.html.slim", stdin: "p style=\"color: red\" Hi\n")
        assert_equal [0, ""], run_cli("lint", "--stdin", "mailers/welcome.html.slim", stdin: "p style=\"color: red\" Hi\n")
      end
      File.write(File.join(project, "app/.super-slim.yml"), "format:\n  max_line_length: 0\n")
      Dir.chdir("app/views") do
        assert_output("", "../.super-slim.yml: `format: max_line_length` must be a whole number above 0\n") do
          assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["format", "."])
        end
      end
    end
  end

  def test_the_search_for_a_configuration_stops_at_the_root_of_the_repository
    in_project do |project|
      File.write(File.join(File.dirname(project), ".super-slim.yml"), "linters:\n  InlineStyles:\n    enabled: true\n")
      Dir.mkdir(".git")
      Dir.chdir("app/views") { assert_equal [0, ""], run_cli("lint", ".") }
      Dir.rmdir(".git")
      Dir.chdir("app/views") { assert_equal 1, run_cli("lint", ".").first }
    end
  end

  def test_config_names_the_configuration_file_for_lint_and_format
    in_project do
      FileUtils.mkdir_p("config")
      File.write("config/super-slim.yml", "linters:\n  InlineStyles:\n    enabled: true\n    exclude: [\"../app/views/mailers/**/*\"]\nformat:\n  max_line_length: 20\n")
      File.write(".super-slim.yml", "linters: 5\n")
      expected = [1, "app/views/posts/show.html.slim:1: [InlineStyles] #{inline_styles_message}\n"]

      assert_equal expected, run_cli("lint", "--config", "config/super-slim.yml", "app")
      assert_equal expected, run_cli("lint", "--config=config/super-slim.yml", "app")
      assert_equal expected, run_cli("lint", "app", "-c", "config/super-slim.yml")
      assert_equal [1, "app/views/mailers/welcome.html.slim\napp/views/posts/show.html.slim\n"], run_cli("format", "--check", "-c", "config/super-slim.yml", "app")
      assert_output("", "config/broken.yml: `linters` must be a mapping\n") do
        File.write("config/broken.yml", "linters: 5\n")
        assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["lint", "--config", "config/broken.yml", "app"])
      end
      assert_output("", /missing\.yml/) { assert_equal SuperSlim::CLI::EX_USAGE, SuperSlim::CLI.new.call(["lint", "-c", "missing.yml"]) }
    end
  end

  def test_config_takes_a_path
    [%w[lint --config], %w[format --config --check], ["lint", "--config", ""], %w[lint --config=], %w[fmt -c]].each do |arguments|
      status, output, errors = run_cli_with_errors(*arguments)

      assert_equal [SuperSlim::CLI::EX_USAGE, ""], [status, output], arguments.join(" ")
      assert_match "--config takes the path of a configuration file", errors
    end
  end

  def test_fmt_leaves_symlinks_and_special_files_found_in_a_directory_alone
    Dir.mktmpdir do |outside|
      victim = File.join(outside, "victim.slim")
      File.write(victim, "div.a\n")
      in_templates("p Hello\n") do |directory|
        File.symlink(victim, File.join(directory, "link.slim"))
        File.mkfifo(File.join(directory, "fifo.slim"))

        assert_equal [0, ""], run_cli("format", ".")
        assert_equal "div.a\n", File.read(victim)
      end
    end
  end

  def test_fmt_keeps_the_mode_of_the_template_it_rewrites
    in_templates("ul\n   li Home\n") do |directory|
      path = File.join(directory, template_name(1))
      File.chmod(0o640, path)

      assert_equal 0, run_cli("format", ".").first
      assert_equal 0o640, File.stat(path).mode & 0o7777
      assert_equal [template_name(1)], Dir.children(directory).grep(/super-slim|\A#{template_name(1)}\z/)
    end
  end

  def test_control_characters_are_escaped_in_what_lint_prints
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        File.write("a\e[2Jb\n::error::x.slim", "p Hello \n")
        status, output = run_cli("lint", ".")

        assert_equal 1, status
        assert_equal ["./a\\e[2Jb\\n::error::x.slim:1: [TrailingWhitespace] Trailing whitespace renders: write it with `'` or `>` instead"], output.lines(chomp: true)
      end
    end
  end

  # `exe/super-slim` loads the checkout it sits in by path: with the gem installed too, a formatter looked up on
  # the load path would be the installed one.
  def test_the_formatter_comes_from_the_copy_of_the_gem_that_was_loaded
    Dir.mktmpdir do |directory|
      FileUtils.mkdir_p(File.join(directory, "super_slim"))
      File.write(File.join(directory, "super_slim/formatter.rb"), "raise 'the formatter of another copy of the gem'\n")
      script = "require #{File.expand_path("../lib/super_slim", __dir__).dump}; print SuperSlim::Formatter.call(%(p\\n   | Hello\\n))"
      output, status = Open3.capture2e(RbConfig.ruby, "-I", directory, "-e", script)

      assert_predicate status, :success?, output
      assert_equal "p\n  | Hello\n", output
    end
  end

  private

  def template_name(number) = format("template_%03d.html.slim", number)

  def inline_styles_message = SuperSlim::Linter.new("InlineStyles" => {"enabled" => true}).call("t.slim", "p style=\"a\" Hi\n").first.message

  # A project/ directory, the current one, in a directory of its own: app/views/posts/show.html.slim with an inline
  # style, too long for 20 columns, and app/views/mailers/welcome.html.slim with another.
  def in_project
    Dir.mktmpdir do |directory|
      project = File.join(directory, "project")
      FileUtils.mkdir_p(%w[posts mailers].map { File.join(project, "app/views", _1) })
      File.write(File.join(project, "app/views/posts/show.html.slim"), "p style=\"color: red\" Hi\n")
      File.write(File.join(project, "app/views/mailers/welcome.html.slim"), "p style=\"color: red\" Hi\n")
      Dir.chdir(project) { yield project }
    end
  end

  def in_templates(source)
    Dir.mktmpdir do |directory|
      (1..TEMPLATE_COUNT).each { File.write(File.join(directory, template_name(_1)), source) }
      Dir.chdir(directory) { yield directory }
    end
  end

  def run_cli(*arguments, **options)
    run_cli_with_errors(*arguments, **options).first(2)
  end

  # An empty environment by default: CI sets GITHUB_ACTIONS, which changes what lint prints.
  def run_cli_with_errors(*arguments, environment: {}, stdin: "")
    original_stdin, stdout, stderr = $stdin, $stdout, $stderr
    $stdin, $stdout, $stderr = StringIO.new(stdin), StringIO.new, StringIO.new
    status = SuperSlim::CLI.new(environment:).call(arguments)
    [status, $stdout.string, $stderr.string]
  ensure
    $stdin, $stdout, $stderr = original_stdin, stdout, stderr
  end
end
