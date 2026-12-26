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
    rubocop("--autocorrect-all")

    assert_equal CORRECTED, File.read(File.join(@directory, "page.html.slim"))
  end

  # Counted with each \r, a correction landed one character further per line above it, and ate a line break.
  def test_autocorrection_of_a_template_with_crlf_line_endings
    output = rubocop("--autocorrect-all", "--format", "emacs", template: %(p Posts\r\n= link_to "Comments", "/"\r\np by alice\r\n))

    assert_equal ["2:11", "2:23"], output.scan(/:(\d+:\d+): C: \[Corrected\]/).flatten
    assert_equal "p Posts\n= link_to 'Comments', '/'\np by alice\n", File.read(File.join(@directory, "page.html.slim"))
  end

  def test_autocorrection_after_multibyte_text
    template = "p café 東京 🎬 \#{foo( 1 )} é \#{bar( 2 )}\r\nruby:\r\n  a = [1,2]\r\np = foo( 1 )\r\n"
    rubocop("--autocorrect-all", template:)
    assert_equal "p café 東京 🎬 \#{foo(1)} é \#{bar(2)}\nruby:\n  a = [1, 2]\np = foo(1)\n",
      File.read(File.join(@directory, "page.html.slim"))
  end

  def test_autocorrection_preserves_text_between_ruby_fragments
    random = Random.new(42)
    alphabet = ["a", "é", "東", "🎬", "\u0301"]
    template = +""
    expected = +""
    100.times do
      text = Array.new(random.rand(1..20)) { alphabet.sample(random:) }.join
      template << "p #{text} \#{foo( 1 )} and \#{bar( 2 )}\n"
      expected << "p #{text} \#{foo(1)} and \#{bar(2)}\n"
    end
    rubocop("--autocorrect-all", template:)
    assert_equal expected, File.read(File.join(@directory, "page.html.slim"))
  end

  def test_a_multiline_attribute_can_overlap_the_next_ruby_range
    template = "ruby x=\": aaaa\n🎬\"\n  a = [1,2]\np = foo( 1 )\n"
    rubocop("--autocorrect-all", template:)
    assert_includes File.read(File.join(@directory, "page.html.slim")), "  a = [1, 2]\np = foo(1)\n"
  end

  def test_a_multibyte_character_before_an_embedded_range_does_not_stop_linting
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
