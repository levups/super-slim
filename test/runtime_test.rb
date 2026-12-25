# frozen_string_literal: true

require "minitest/autorun"
require "super_slim"

# Names known only at render time come from data: they must not open an attribute or a tag of their own.
class RuntimeTest < Minitest::Test
  def test_separators_in_a_data_key_cannot_add_an_attribute
    ["\t", "\n", "\f", "\r", " ", "\0"].each do |separator|
      exception = assert_raises(SuperSlim::InvalidAttributeNameError) { render("a data=meta", meta: {"x#{separator}onclick" => "alert(1)"}) }
      assert_includes exception.message, "data-x#{separator}onclick"
    end
  end

  def test_a_template_name_with_a_control_character_next_to_a_splat_raises
    assert_raises(SuperSlim::InvalidAttributeNameError) { render(%(a*attributes x\u0001y="1"), attributes: {}) }
  end

  def test_dynamic_attribute_uses_the_value_once_and_only_true_is_bare
    truthy = Object.new
    def truthy.==(_other) = true
    def truthy.to_s = "a&b"

    values = [nil, false, 0, "", true, truthy]
    source = "- values.size.times do\n  p title=values.shift"
    expected = '<p></p><p></p><p title="0"></p><p title=""></p><p title></p><p title="a&amp;b"></p>'
    assert_equal expected, render(source, values:)
    assert_empty values
  end

  def test_dynamic_attribute_can_end_in_a_separate_expression
    assert_equal "<p></p>", render("p title=true;nil")
    assert_equal '<p title=""></p>', render("p title=nil;42")
  end

  def test_separators_in_a_splat_key_cannot_add_an_attribute
    assert_raises(SuperSlim::InvalidAttributeNameError) { render("a*attributes", attributes: {"title\nonclick" => "alert(1)"}) }
    assert_raises(SuperSlim::InvalidAttributeNameError) { render("a*attributes", attributes: {"" => "x"}) }
  end

  def test_a_dynamic_tag_name_cannot_carry_attributes_or_markup
    ["img src=x onerror=alert(1)", "img/src=x/onerror=alert(1)", "<script>", "a\thref=x", "1a"].each do |tag|
      assert_raises(SuperSlim::InvalidTagNameError) { render("*attributes Hello", attributes: {tag:}) }
    end
  end

  def test_valid_dynamic_tag_names_still_render
    assert_equal "<my-card>Hello</my-card>", render("*attributes Hello", attributes: {tag: "my-card"})
    assert_equal %(<svg:rect aria-label="Close"></svg:rect>), render("*attributes", attributes: {:tag => "svg:rect", "aria-label" => "Close"})
    assert_equal "<div>Hello</div>", render("*attributes Hello", attributes: {tag: ""})
  end

  def test_a_falsy_html_safe_option_renders_dynamic_classes_and_splats
    [nil, false].each do |html_safe|
      assert_equal %(<p class="a b"></p><a href="/"></a>), render(%(p class=klass\na*{href: "/"}), html_safe:, klass: %w[a b])
    end
  end

  private

  def render(source, html_safe: String.method_defined?(:html_safe?), **locals)
    scope = binding
    locals.each { |name, value| scope.local_variable_set(name, value) }
    scope.eval(SuperSlim.compile(source, html_safe:))
  end
end
