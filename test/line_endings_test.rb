# frozen_string_literal: true

require "minitest/autorun"
require "slim"
require "super_slim"

class LineEndingsTest < Minitest::Test
  TEMPLATE = "ul\n  - %w[alice bob].each do |name|\n    li = name\n\np\n  | Hello\n    world\n"

  def test_crlf_templates_render_like_lf_templates
    assert_equal render(TEMPLATE), render(TEMPLATE.gsub("\n", "\r\n"))
  end

  def test_attribute_slices_cross_continuations_with_multibyte_text
    source = "p title=\"café\n  東京\" lang=(%w[fr ja].fetch(1))"
    expected = "<p title=\"café\n東京\" lang=\"ja\"></p>"
    assert_equal expected, render(source)
    assert_equal expected, render(source.gsub("\n", "\r\n"))
  end

  def test_ruby_attribute_keeps_the_comma_across_physical_lines
    source = "p title=(['café',\n  '東京'].join(' ')) lang='fr'"
    assert_equal '<p title="café 東京" lang="fr"></p>', render(source)
  end

  def test_a_carriage_return_inside_a_line_stays_like_in_slim
    source = "p a\rb\r\n\r\nspan c\r"
    assert_equal Slim::Template.new { source }.render, render(source)
  end

  private

  def render(source)
    eval(SuperSlim.compile(source)) # rubocop:disable Security/Eval -- the template is the test's own
  end
end
