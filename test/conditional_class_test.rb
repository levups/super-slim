# frozen_string_literal: true

require "minitest/autorun"
require "action_view"
require "super_slim"

class ConditionalClassTest < Minitest::Test
  attr_reader :output_buffer

  def active?
    @output_buffer << "!"
    raise "error" if @fail
    true
  end

  def test_conditional_classes
    random = Random.new(42)
    2_000.times do
      names = %w[card wide].take(random.rand(3))
      extra = ["active", "a:b text-end", "a&b", "", "a<b"].sample(random:)
      keyword = %w[if unless].sample(random:)
      flag = [true, false, nil, 0].sample(random:)
      label = ["Save", "x" * 300, "é"].sample(random:)
      source = %(p#{names.map { ".#{_1}" }.join} class=(#{extra.inspect} #{keyword} @flag) title="label" #{label})
      @flag = flag
      active = (keyword == "if") ? flag : !flag
      names << ERB::Escape.html_escape(extra) if active && !extra.empty?
      classes = names.empty? ? "" : %( class="#{names.join(" ")}")
      assert_equal %(<p#{classes} title="label">#{label}</p>), instance_eval(SuperSlim.compile(source)), source
    end
  end

  def test_a_predicate_can_write_to_the_buffer_or_raise
    ruby = SuperSlim.compile('.card class=("active" if active?)', rails: true)
    @output_buffer = ActionView::OutputBuffer.new
    assert_equal '<div! class="card active"></div>', instance_eval(ruby).to_s
    @fail = true
    @output_buffer = ActionView::OutputBuffer.new
    assert_raises(RuntimeError) { instance_eval(ruby) }
    assert_equal "<div!", output_buffer.to_s
  end

  def test_an_omitted_class_produces_no_empty_streaming_chunk
    chunks = []
    @output_buffer = ActionView::StreamingBuffer.new(chunks.method(:<<))
    @flag = false
    @id = 42
    instance_eval(SuperSlim.compile('p class=("active" if @flag) id=@id', rails: true))
    assert_equal '<p id="42"></p>', chunks.join
    refute_includes chunks, ""
  end

  def test_consecutive_classes_before_an_interpolation
    @flag = true
    @label = "A&B"
    source = "p.a class=('one' if @flag)\np.b class=('two' unless @flag) Hi \#{@label}"
    assert_equal '<p class="a one"></p><p class="b">Hi A&amp;B</p>', instance_eval(SuperSlim.compile(source))
  end
end
