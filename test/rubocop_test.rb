# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "tmpdir"

class RuboCopTest < Minitest::Test
  TEMPLATE = <<~'SLIM'
    - if foo == nil
      p class=bar( 1 ) title="x #{baz.map{|i| i}}" = qux "a",
        'b'
    - items.each do |item|
      == item.name.to_s()
    - case x
    - when 'a', "b"
      | Hi #{{raw "y"}}
    ruby:
      w = [1,2]
    span> data-a="1" = puts "out"
  SLIM

  CORRECTED = <<~'SLIM'
    - if foo.nil?
      p class=bar(1) title="x #{baz.map { |i| i }}" = qux 'a',
        'b'
    - items.each do |item|
      == item.name.to_s
    - case x
    - when 'a', 'b'
      | Hi #{{raw 'y'}}
    ruby:
      w = [1, 2]
    span> data-a="1" = puts 'out'
  SLIM

  def test_offenses_point_at_the_template
    assert_equal ["1:10 Style/NilComparison", "2:15 Layout/SpaceInsideParens", "2:17 Layout/SpaceInsideParens",
      "2:38 Layout/SpaceBeforeBlockBraces", "2:38 Layout/SpaceInsideBlockBraces", "2:44 Layout/SpaceInsideBlockBraces",
      "2:54 Style/StringLiterals", "5:20 Style/MethodCallWithoutArgsParentheses", "7:13 Style/StringLiterals",
      "8:15 Style/StringLiterals", "10:9 Layout/SpaceAfterComma", "11:25 Style/StringLiterals"],
      rubocop("--format", "emacs").scan(/:(\d+:\d+): C: \[Correctable\] (\S+):/).map { _1.join(" ") }
  end

  def test_autocorrection_writes_into_the_template
    assert_equal CORRECTED, autocorrected(TEMPLATE)
  end

  # Counted with each \r, a correction landed one character further per line above it, and ate a line break.
  def test_autocorrection_of_a_template_with_crlf_line_endings
    output = rubocop("--autocorrect-all", "--format", "emacs", template: %(p Posts\r\n= link_to "Comments", "/"\r\np by alice\r\n))

    assert_equal ["2:11", "2:23"], output.scan(/:(\d+:\d+): C: \[Corrected\]/).flatten
    assert_equal "p Posts\n= link_to 'Comments', '/'\np by alice\n", File.read(File.join(@directory, "page.html.slim"))
  end

  def test_autocorrection_after_multibyte_text
    template = "p café 東京 🎬 \#{foo( 1 )} é \#{bar( 2 )}\r\nruby:\r\n  a = [1,2]\r\np = foo( 1 )\r\n"
    assert_equal "p café 東京 🎬 \#{foo(1)} é \#{bar(2)}\nruby:\n  a = [1, 2]\np = foo(1)\n", autocorrected(template)
  end

  def test_autocorrection_of_ruby_on_the_line_of_its_engine
    template = "ruby: a = foo( 1 )\n  b = [1,2]\np é\nruby: c = foo( 1 )\nli: ruby: d = [1,2]\n"
    assert_equal "ruby: a = foo(1)\n  b = [1, 2]\np é\nruby: c = foo(1)\nli: ruby: d = [1, 2]\n", autocorrected(template)
  end

  def test_autocorrection_leaves_alone_ruby_that_continues_below_the_line_of_its_engine
    ["ruby: sql = <<~SQL\n  SELECT 1\n  SQL\n", "ruby: puts <<~SQL\n  SELECT 1\n  SQL\n", "ruby: begin\n    foo( 1 )\n  rescue KeyError\n    bar\n  end\n",
      "ruby: a = foo\n    .map do\n      bar( 1 )\n    end\n"].each do |block|
      assert_equal "#{block}p = foo(1)\n", autocorrected("#{block}p = foo( 1 )\n")
    end
  end

  def test_autocorrection_keeps_comments_inside_their_ruby_block
    template = "ruby:\n  a = 1\n  # note\nruby: # note\n  b = 2\n  # note\np = a + b\n"
    assert_equal template, autocorrected(template)
  end

  def test_autocorrection_splits_no_line_of_ruby
    template = "ruby:\n  def a # note\n    <<~sql\n      SELECT 1\n    sql\n  end\n  [ 1,\n    2\n  ]\n- a($!)\np \#{begin a end until b}\n"
    assert_equal "#{template}- b if d && c\n", autocorrected("#{template}- b if c if d\n")
  end

  def test_autocorrection_writes_no_quote_right_after_an_equals_sign
    template = "p é\nh1 =\"a\"\nh1 ==\"a\"\nh1 =%q(a)\nh1 =>\"a\"\n"
    assert_equal "#{template}h1 = 'a'\n", autocorrected("#{template}h1 = \"a\"\n")
  end

  def test_autocorrection_keeps_code_continued_on_the_next_line
    template = "= a b: [:c, :d,\n  :e]\n= a 1,\n  2 if b\ndiv data={ \\\n  a: 1 \\\n}\n"
    assert_equal "#{template}p = foo(1)\n", autocorrected("#{template}p = foo( 1 )\n")
  end

  # link_to("a", b) + " c" is HTML-safe, "#{link_to("a", b)} c" is not: Rails would escape the link.
  def test_autocorrection_keeps_concatenated_html_safe
    assert_equal "= a(1) + ' c'\n", autocorrected("= a( 1 ) + ' c'\n")
  end

  def test_autocorrection_of_a_ruby_block_below_a_multiline_attribute
    template = "ruby x=\":\n🎬\"\n  a = [1,2]\np = foo( 1 )\n"
    assert_equal "ruby x=\":\n🎬\"\n  a = [1, 2]\np = foo(1)\n", autocorrected(template)
  end

  def test_autocorrection_leaves_alone_a_ruby_block_that_starts_before_a_multiline_attribute_ends
    template = "ruby x=': sql = <<~SQL\na long title'\n  SELECT count( 1 )\n  SQL\np = foo( 1 )\n"
    assert_equal template.sub("foo( 1 )", "foo(1)"), autocorrected(template)
  end

  def test_autocorrection_leaves_the_text_of_a_multiline_engine_attribute_alone
    template = "ruby x=': a = 1\nfoo( 1 ) # é'\np = bar( 2 )\n"
    assert_equal "ruby x=': a = 1\nfoo( 1 ) # é'\np = bar(2)\n", autocorrected(template)
  end

  def test_a_multibyte_character_in_a_multiline_engine_attribute_does_not_stop_linting
    template = "ruby x=\": a\né\"\np = foo( 1 )\n"
    assert_includes rubocop("--format", "simple", template:), "Layout/SpaceInsideParens"
  end

  def test_a_template_super_slim_cannot_parse_has_no_offense
    assert_includes rubocop("--format", "simple", template: "p(\n"), "no offenses detected"
  end

  def test_a_broken_super_slim_configuration_leaves_rubocop_running
    output = rubocop("--format", "simple", template: "p = foo( 1 )\n", config: "linters: 5\n")
    assert_includes output, "Layout/SpaceInsideParens"
  end

  def teardown
    FileUtils.rm_rf(@directory)
  end

  private

  def autocorrected(template)
    rubocop("--autocorrect-all", template:)
    File.read(File.join(@directory, "page.html.slim"))
  end

  # A process of its own: RuboCop memoizes the working directory and the project root.
  def rubocop(*options, template: TEMPLATE, config: nil)
    @directory = Dir.mktmpdir
    File.write(File.join(@directory, "page.html.slim"), template)
    File.write(File.join(@directory, ".super-slim.yml"), config) if config
    File.write(File.join(@directory, ".rubocop.yml"), <<~YAML)
      plugins:
        - super-slim
      AllCops:
        NewCops: disable
        SuggestExtensions: false
    YAML
    IO.popen([Gem.ruby, Gem.bin_path("rubocop", "rubocop"), "--cache", "false", *options, "page.html.slim"], chdir: @directory, &:read)
  end
end
