# frozen_string_literal: true

require "minitest/autorun"
require "super_slim"

# Names known only at render time come from data: they must not open an attribute or a tag of their own.
class RuntimeTest < Minitest::Test
  def test_symbol_and_string_keys_render_the_same_across_splats
    random = Random.new(42)
    values = [nil, true, false, 0, -1, :post, "", "a<b", "a & b", '"tag"', "é", %w[a b], {id: 42}]
    2_000.times do
      names = [:id, :title, :hidden, :class, :aria, :data, :"data-index"].shuffle(random:)
      attributes = names.take(random.rand(8)).to_h { |name| [name, values.sample(random:)] }
      expected = render("p *attributes", attributes: attributes.transform_keys(&:to_s))
      assert_equal expected, render("p *attributes", attributes:), attributes.inspect
    end
  end

  def test_mixed_keys_and_nested_attributes_can_still_collide
    assert_equal '<p class="a b"></p>', render("p *attributes", attributes: {:class => "a", "class" => "b"})
    assert_raises(RuntimeError) { render("p *attributes", attributes: {:id => "a", "id" => "b"}) }
    assert_raises(RuntimeError) { render("p *attributes", attributes: {data: {id: 1}, "data-id": 2}) }
  end

  def test_a_skipped_value_does_not_make_an_invalid_name_valid
    assert_equal "<p></p>", render("p *attributes", attributes: {"a b": nil})
    assert_equal "<p></p>", render("p *attributes", attributes: {"a b": false})
    2.times do
      assert_raises(SuperSlim::InvalidAttributeNameError) { render("p *attributes", attributes: {"a b": "x"}) }
    end
  end

  def test_a_value_can_change_the_next_attribute
    title = +"Post"
    attributes = {title:, data: "x"}
    title.define_singleton_method(:to_s) do
      attributes[:data] = {id: 42}
      super()
    end
    assert_equal '<p title="Post" data-id="42"></p>', render("p *attributes", attributes:)
  end

  def test_a_splat_uses_each_and_respects_the_values_comparison_with_false
    hidden = Class.new(String) do
      def !=(other)
        (other == false) ? false : super
      end
    end
    attributes = {id: 1}
    attributes.define_singleton_method(:each) do |&block|
      block.call("id", 42)
      block.call(:title, hidden.new("ignored"))
    end
    assert_equal '<p id="42"></p>', render("p *attributes", attributes:)
  end

  def test_a_splat_can_use_the_value_returned_by_the_block
    attributes = {}
    attributes.define_singleton_method(:each) do |&block|
      block.call(:"data-page", 1) == "1" && block.call(:title, "Post")
    end
    2.times do
      assert_equal '<p data-page="1" title="Post"></p>', render("p *attributes", attributes:)
    end
  end

  def test_separators_in_a_data_key_cannot_add_an_attribute
    ["\t", "\n", "\f", "\r", " ", "\0"].each do |separator|
      exception = assert_raises(SuperSlim::InvalidAttributeNameError) { render("a data=meta", meta: {"x#{separator}onclick" => "alert(1)"}) }
      assert_includes exception.message, "data-x#{separator}onclick"
    end
  end

  def test_a_template_name_with_a_control_character_next_to_a_splat_raises
    assert_raises(SuperSlim::InvalidAttributeNameError) { render(%(a*attributes x\u0001y="1"), attributes: {}) }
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
