# frozen_string_literal: true

require "minitest/autorun"
require "action_view"
require "super_slim"

class ConditionalClassTest < Minitest::Test
  attr_reader :output_buffer

  def active?
    @output_buffer << "!"
    true
  end

  def test_conditional_classes
    [[], %w[card], %w[card wide]].product(["active", "a:b text-end", "a&b", "", "a<b"], %w[if unless], [true, false, nil, 0]) do |shortcuts, extra, keyword, flag|
      source = %(p#{shortcuts.map { ".#{_1}" }.join} class=(#{extra.inspect} #{keyword} @flag) title="label" Save)
      @flag = flag
      active = (keyword == "if") ? flag : !flag
      names = (active && !extra.empty?) ? [*shortcuts, ERB::Escape.html_escape(extra)] : shortcuts
      classes = names.empty? ? "" : %( class="#{names.join(" ")}")
      assert_equal %(<p#{classes} title="label">Save</p>), instance_eval(SuperSlim.compile(source)), source
    end
  end

  def test_a_predicate_can_write_to_the_buffer
    @output_buffer = ActionView::OutputBuffer.new
    ruby = SuperSlim.compile('.card class=("active" if active?)', rails: true)
    assert_equal '<div! class="card active"></div>', instance_eval(ruby).to_s
  end
end
