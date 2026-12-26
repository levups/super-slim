# frozen_string_literal: true

require "minitest/autorun"
require "slim"
require "super_slim"

class FormatterTest < Minitest::Test
  def test_structure_after_a_multiline_expression_and_a_blank_line
    expected = "section\n  = title(\n    user)\n\n  p Hi\nfooter\n"
    assert_formats expected, "section\n    = title(\n      user)\n\n    p Hi\nfooter\n"
  end

  def test_indents_two_spaces_per_level
    assert_formats "ul\n  li\n    a href=\"/\" Home\n", "ul\n    li\n       a href=\"/\" Home\n"
  end

  def test_shifts_text_blocks_whole_to_keep_the_whitespace_they_render
    assert_formats "div\n  |\n    one\n      two\n", "div\n    |\n      one\n        two\n"
  end

  def test_keeps_trailing_spaces_of_engine_text_before_a_multiline_attribute_ends
    assert_formats "javascript x=\": one()  \nb\"\n  two()\n", "javascript x=\": one()  \nb\"  \n  two()\n"
  end

  def test_shifts_text_blocks_indented_with_tabs
    assert_formats "div\n  p\n    |\n        one\n            two\n", "div\n\tp\n\t\t|\n\t\t\tone\n\t\t\t\ttwo\n"
  end

  def test_spaces_control_and_output_markers
    assert_formats "- x = 1\n= x\n=> x\np = x\np == x\n", "-x = 1\n=x\n=>x\np=x\np==x\n"
  end

  def test_drops_redundant_div
    assert_formats ".card\n#main\n", "div.card\ndiv#main\n"
  end

  def test_collapses_blank_lines_and_ends_with_one_newline
    assert_formats "p\n\np\n", "\n\np\n\n\n\np\n\n\n"
  end

  def test_keeps_blank_lines_and_trailing_whitespace_that_render
    source = "javascript:\n  one()\n\n\n  two()\np Hello \n"

    assert_equal source, SuperSlim::Formatter.call(source)
  end

  # simple_form's generator template: formatted, `= f.input` left `.form-inputs` and the blank line went.
  def test_leaves_a_generator_template_with_erb_lines_alone
    source = <<~SLIM
      = simple_form_for(@<%= singular_table_name %>) do |f|
        = f.error_notification

        .form-inputs
      <%- attributes.each do |attribute| -%>
          = f.<%= attribute.reference? ? :association : :input %> :<%= attribute.name %>
      <%- end -%>

        .form-actions
          = f.button :submit
    SLIM

    assert_equal source, SuperSlim::Formatter.call(source)
    assert_equal source, SuperSlim::Formatter.new(max_line_length: 40).call(source)
  end

  def test_leaves_an_erb_template_slim_cannot_read_alone
    # From slim-rails' scaffold form.
    source = <<~SLIM
      = form_with(model: <%= model_resource_name %>) do |form|
      <% attributes.each do |attribute| -%>
        div
      <% if attribute.password_digest? -%>
          = form.password_field :password

        div
          = form.password_field :password_confirmation
      <% else -%>
          = form.<%= attribute.field_type %> :<%= attribute.column_name %>
      <% end -%>
      <% end -%>
        div
          = form.submit
    SLIM

    assert_raises(SuperSlim::Error) { SuperSlim::Parser.new.call(source) }
    assert_equal source, SuperSlim::Formatter.call(source)
  end

  def test_leaves_an_erb_template_alone_after_a_byte_order_mark
    source = "﻿<%- if post.published? -%>\ndiv\n    p Published\n<%- end -%>\n"

    assert_equal source, SuperSlim::Formatter.call(source)
  end

  def test_still_refuses_what_slim_cannot_read_beside_erb_lines_in_text_or_code
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("div\n  javascript:\n    <% if (post) { %>\n p Hello\n") }
    assert_raises(SuperSlim::Error) { SuperSlim::Formatter.call("div\n  erb:\n    <% if post %>\n") }
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("<% if post %>\np caf\xE9\n") }
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("<% if caf\xE9 %>\ndiv\n    p Hello\n<% end %>\n") }
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("<% if post\ndiv\n  p(\np 100%>\n") }
  end

  # A generator's ERB opens its lines and closes with `-%>`: an EJS line in a view is markup Slim refuses to render.
  def test_still_refuses_erb_lines_slim_cannot_read_in_a_view
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("img/\n  <% if (post) { %>\nul\n     li Hello\n") }
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("script type=\"text/template\"\n    p\n  <% if (post) { %>\n") }
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("img/\n  <% if (post) { -%>\nul\n     li Hello\n") }
    assert_raises(SuperSlim::SyntaxError) { SuperSlim::Formatter.call("script type=\"text/template\"\n    p\n  <% if (post) { -%>\n") }
  end

  # ERB leaves a blank line for a tag without `-%>`.
  def test_leaves_an_erb_template_alone_that_reads_once_erb_runs
    source = "div\n  p\n<%- if attribute.required? %>\n    span\n  em\n<% end -%>\n"

    assert_raises(SuperSlim::Error) { SuperSlim::Parser.new.call(source) }
    assert_equal source, SuperSlim::Formatter.call(source)
  end

  # Slim reads the ERB line as code continued after the comma.
  def test_leaves_an_erb_template_alone_whose_erb_line_continues_code
    source = "= f.input :title,\n<%- if attribute.required? -%>\n          required: true\n"

    assert_equal source, SuperSlim::Formatter.call(source)
  end

  # ERB's trim mode drops a `<%- -%>` line with its line break: the code goes on after the comma.
  def test_leaves_an_erb_template_alone_whose_erb_lines_cut_continued_code
    source = "= simple_form_for(@post) do |f|\n  = f.input :title,\n<%- if attribute.required? -%>\n    required: true,\n<%- end -%>\n    label: \"Title\"\n"

    assert_raises(SuperSlim::Error) { SuperSlim::Parser.new.call(source) }
    assert_equal source, SuperSlim::Formatter.call(source)
  end

  # The ERB check reads bytes: a template read under a C locale is formatted as before.
  def test_formats_a_template_whose_encoding_is_not_utf8_yet
    assert_formats "ul\n  li café\n", "ul\n   li café\n".dup.force_encoding(Encoding::US_ASCII)
  end

  def test_formats_templates_whose_erb_tags_stay_within_a_line
    assert_formats %(h1 <%= human_name %>\n= link_to "New <%= human_name %>", <%= new_helper %>\n), %(h1 <%= human_name %>\n=link_to "New <%= human_name %>", <%= new_helper %>\n)
    assert_formats %(p title="<%= title %>"\n  | Hello\n), %(p title="<%= title %>"\n    | Hello\n)
  end

  def test_formats_templates_with_erb_lines_in_text_and_embedded_code
    assert_formats "p\n  |\n    <% if (post) { %>\n    Hello\n", "p\n    |\n      <% if (post) { %>\n      Hello\n"
    assert_formats "div\n  javascript:\n    <% if (post) { %>\n", "div\n    javascript:\n      <% if (post) { %>\n"
  end

  # Both render their trailing whitespace: stripped, the formatter refused the whole template.
  def test_keeps_trailing_whitespace_of_inline_html_and_of_a_quoted_value_that_goes_on
    assert_formats "p\n  <em>Posts</em>  \n", "p\n    <em>Posts</em>  \n"
    assert_formats %(p title="Posts  \n  and comments"\n), %(p title="Posts  \n  and comments"\n)
    assert_formats %(p(id="post"\n  title="Posts  \n  and comments")\n), %(p(id="post"\n  title="Posts  \n  and comments")  \n)
    assert_formats %(p title="Posts\n  and\n  comments"\n), %(p title="Posts\n  and  \n  comments"\n)
  end

  def test_leaves_the_lines_between_format_off_and_on_as_written_shifted_with_their_block
    source = "table\n    / super-slim:format off\n    tr: td  =  t(\".empty\")\n\n\n    tr: td  x\n    / super-slim:format on\n    tr: td  =  1\n"
    expected = "table\n  / super-slim:format off\n  tr: td  =  t(\".empty\")\n\n\n  tr: td  x\n  / super-slim:format on\n  tr\n    td = 1\n"

    assert_equal expected, SuperSlim::Formatter.call(source)
    assert_equal expected, SuperSlim::Formatter.new(max_line_length: 20).call(source)
  end

  def test_a_literal_class_before_a_conditional_one_becomes_a_shortcut
    assert_wraps %(a.nav-link class=("active" if current) href=url Home\n), %(a class="nav-link" class=("active" if current) href=url Home\n), max_line_length: 80
  end

  def test_format_off_without_on_leaves_the_rest_of_its_block_as_written
    assert_formats "p = 1\n/ super-slim:format off\np  =  2\ndiv(a=\"1\"   b=\"2\")\n", "p  =  1\n/ super-slim:format off\np  =  2\ndiv(a=\"1\"   b=\"2\")\n"
    assert_formats "div\n  div\n    / super-slim:format off\n    p    a\n  span\n    b = 1\n",
      "div\n    div\n        / super-slim:format off\n        p    a\n    span\n        b  =  1\n"
  end

  def test_format_directives_deeper_than_the_off_are_left_as_written
    assert_formats "div\n  / super-slim:format off\n  ul\n       li\n         / super-slim:format on\n         a x\n", "div\n    / super-slim:format off\n    ul\n         li\n           / super-slim:format on\n           a x\n"
    assert_formats "/ super-slim:format off\ndiv\n  / super-slim:format off\n  p  =  1\nspan  =  2\n", "/ super-slim:format off\ndiv\n  / super-slim:format off\n  p  =  1\nspan  =  2\n"
  end

  def test_blank_lines_closing_a_format_off_block_are_formatted
    assert_formats "div\n  / super-slim:format  off\n  p  a\n\nspan = 1\n", "div\n  / super-slim:format  off\n  p  a\n\n\n\nspan  =  1\n"
  end

  def test_is_idempotent
    formatted = SuperSlim::Formatter.call("div\n   - if x\n      p=y\n   - else\n      |  a\n          b\n")

    assert_equal formatted, SuperSlim::Formatter.call(formatted)
  end

  def test_wraps_attributes_one_per_line_inside_delimiters
    assert_wraps %(a.btn(\n  href="/posts/1"\n  data-turbo="false"\n) Edit\n), %(a.btn href="/posts/1" data-turbo="false" Edit\n)
    assert_wraps %(li\n  a(\n    href=url\n    disabled\n  ) = title\n), %(li: a{href=url disabled} = title\n), max_line_length: 20
  end

  def test_wraps_attributes_inside_the_configured_delimiters
    expected = %(a.btn {\n  href="/posts/1"\n  data-turbo="false"\n} Edit\n)

    assert_wraps expected, %(a.btn href="/posts/1" data-turbo="false" Edit\n), attribute_delimiters: "{}"
    assert_wraps expected, %(a.btn(href="/posts/1" data-turbo="false") Edit\n), attribute_delimiters: "{}"
    assert_wraps %(p[\n  class=classes\n  title="A long title"\n]\n), %(p class=classes title="A long title"\n), attribute_delimiters: "[]"
  end

  def test_refuses_unknown_attribute_delimiters
    assert_raises(ArgumentError) { SuperSlim::Formatter.new(max_line_length: 80, attribute_delimiters: "<>") }
  end

  def test_keeps_a_line_that_ends_with_a_modifier_whole
    source = %(td = link_to post.title, post_path(post) if post.published?\n)

    assert_equal source, SuperSlim::Formatter.new(max_line_length: 30).call(source)
    assert_wraps %(= link_to post.title,\n  (post_path(post) if post.published?)\n), %(= link_to post.title, (post_path(post) if post.published?)\n)
  end

  def test_spreads_the_arguments_of_a_call_one_per_line_after_commas
    assert_wraps %(= link_to "Edit, now",\n  edit_post_path(post, x: 1),\n  class: "btn"\n), %(= link_to "Edit, now", edit_post_path(post, x: 1), class: "btn"\n),
      max_line_length: 31
    assert_wraps %(- links = [\\\n  root_path,\n  posts_path]\n), %(- links = [root_path, posts_path]\n), max_line_length: 20
  end

  def test_wraps_into_a_layout_that_the_next_pass_keeps
    assert_wraps %(= link_to post.title,\n  post_path(post, 1),\n  class: "btn"\n), %(= link_to  post.title, post_path(post, 1), class: "btn"\n), max_line_length: 21
    assert_wraps %(= link_to post.title,\n  post,\n  data: {turbo: true, id: 1},\n  class: "btn btn-primary-lg"\n),
      %(= link_to post.title, post, data: { turbo: true, id: 1 }, class: "btn btn-primary-lg"\n)
    assert_wraps %(ruby:\n  a = 1\n  b = 2\n  c = 3\n  title(a, b)\n), %(ruby:\n  a = 1\n  b = 2\n  c = 3\n- title(a,\n  b)\n)
    assert_wraps %(ruby:\n  title(a, b)\n  a = 1\n  b = 2\n), %(- title(a,\n  b)\nruby:\n  a = 1\n  b = 2\n)
    assert_wraps %(a.card = wrap do\n  / comment\n    ignored\n), %(a.card\n  = wrap do\n    / comment\n      ignored\n)
  end

  def test_leaves_a_long_rescue_or_ensure_line_whole
    source = %(- begin\n  p = post.title\n- rescue ActiveRecord::RecordNotFound, ArgumentError\n  p Missing\n- ensure\n  p Done\n)

    assert_wraps source, source
    assert_wraps source, source, max_line_length: 5
  end

  def test_spreads_code_in_a_layout_slim_reads
    assert_wraps %(= link_to "Read the whole post",\n  post_path(post),\n  class: "btn btn-primary"\n),
      %(= link_to "Read the whole post", post_path(post), class: "btn btn-primary"\n), max_line_length: 40
  end

  def test_puts_a_first_argument_that_passes_the_limit_on_a_line_of_its_own
    assert_wraps %(= some_long_helper_name \\\n  "first argument",\n  second\n), %(= some_long_helper_name "first argument", second\n), max_line_length: 40
  end

  def test_leaves_code_whole_when_its_head_passes_the_limit_and_its_arguments_fit_one_line
    source = %(p\n  = label(post.created_at).sub("aa", "a").sub("bb", "b").sub("cc", "c")\n= post.author.published_posts.recent.where(title: 1, b: 2)\n) +
      %(= post.author(alice).published_posts.where(foo(1, 2))\n= link_to_the_edit_page_of_the_post_by_alice(post, author)\n) +
      %(= post.author_of_the_post_by_alice.each_slice("aaaaaaaaaaaaaaaaaaaaaaaaa", b) do |x|\n  p = x\n)

    assert_wraps source, source, max_line_length: 40
    assert_wraps %(= post.author(alice).published_posts.select(\\\n  :title,\n  :body,\n  :created_at,\n  :author_id)\n),
      %(= post.author(alice).published_posts.select(:title, :body, :created_at, :author_id)\n), max_line_length: 40
  end

  def test_spreads_the_only_argument_when_it_is_a_call_or_a_hash
    assert_wraps %(= render Card.new(\\\n  title: post.title,\n  body: post.body)\n), %(= render Card.new(title: post.title, body: post.body)\n)
    assert_wraps %(= render({\\\n  partial: "a/partial",\n  locals: {post: post}})\n), %(= render({partial: "a/partial", locals: {post: post}})\n), max_line_length: 20
  end

  def test_spreads_a_block_argument_last
    assert_wraps %(= link_to post.title,\n  post_path(post),\n  &block\n), %(= link_to post.title, post_path(post), &block\n)
    assert_wraps %(= link_to post.title,\n  data: post_data(&block)\n), %(= link_to post.title, data: post_data(&block)\n)
  end

  def test_leaves_alone_the_lines_it_cannot_spread_and_wraps_the_others
    untouched = %(- words = %w[alpha bravo charlie delta]\n- list[first_key, second_key] = value\n= form.radio label: post.title, hint: -> do\n  p Hint\n)

    assert_wraps %(#{untouched}= link_to post.title,\n  post_path(post)\n), %(#{untouched}= link_to post.title, post_path(post)\n)
  end

  def test_starts_a_block_right_after_the_line_that_opens_it
    assert_formats "= nicely_centered_content do\n  h1 = t(\".title\")\n\np\n", "= nicely_centered_content do\n\n  h1 = t(\".title\")\n\np\n"
    assert_formats "p\n  | text\n\n    more\n", "p\n  | text\n\n    more\n"
  end

  def test_sets_a_partial_signature_apart_from_its_body
    assert_formats "/# locals: (product:)\n\n- if product\n  p = product.name\n", "/# locals: (product:)\n- if product\n  p = product.name\n"
    assert_formats "/# locals: (a:)\n\np = a\n", "\n/# locals: (a:)\np = a\n"
  end

  def test_writes_the_do_that_slim_adds_to_ruby_code_with_children
    assert_formats "= link_to root_path do\n  = fa_icon \"bell\"\n- posts.each do\n  p\n", "= link_to root_path\n  = fa_icon \"bell\"\n- posts.each\n\n  p\n"
    assert_wraps "= foo(a, b) do\n  p\n", "= foo(a,\n  b)\n  p\n"
    untouched = "= f.label :name\n  / a comment opens no block\n- if x\n  p\n- while false\n  p\n= render Card.new # card\n  p\n= form_with(model: x) { |form|\n  = form.text\n"
    assert_formats untouched, untouched
  end

  def test_moves_an_only_child_onto_its_tag_when_both_fit
    assert_wraps "tr\n  td.muted = admin.name\n  td Total\n", "tr\n  td.muted\n    = admin.name\n  td\n    | Total\n"
    assert_wraps "p Hello\ndiv\n", "p\n  | Hello\ndiv\n"
    untouched = "p\n  | a = b\np\n  | Hello  \np\n  | href=\"x\" text\np\n  | .lead\ntd\n  = a\n  = b\np\n  | text\n    goes on\np\n  / comment\n  | text\n"
    assert_wraps untouched, untouched
    assert_wraps "p\n  = a_call_too_long\n", "p\n  = a_call_too_long\n", max_line_length: 15
  end

  def test_nests_inline_tags_one_per_line
    assert_formats "table\n  tr\n    td colspan=8 = t(\".empty\")\n", "table\n  tr: td colspan=8 = t(\".empty\")\n"
    assert_formats ".a\n  .b\n    p = x\n      span\np after\n", "div.a : div.b: p  =  x\n  span\np after\n"
    assert_formats "td\n  a(href=\"/\"\n    class=\"x\") Link\n", "td: a(href=\"/\"\n  class=\"x\") Link\n"
    untouched = "p: b text\n  continued text\n"
    assert_formats untouched, untouched
  end

  def test_keeps_the_layout_when_a_wrap_slim_cannot_read_holds_three_ruby_lines
    formatter = formatter_wrapping_into("- a = 1\n- b = 2\n- c = 3\n  p\n p\n")

    assert_equal "p\n", formatter.call("p\n")
  end

  def test_format_off_keeps_inline_tags_and_ruby_lines_as_written
    untouched = "table\n  / super-slim:format off\n  tr: td x\n  - a = 1\n  - b = 2\n  - c = 3\n  / super-slim:format on\n  tr\n    td y\n"
    assert_formats untouched, untouched
  end

  def test_negated_if_without_else_reads_as_unless
    assert_formats "div\n  - unless @product.commercialized?\n    p Soon\n", "div\n  - if !@product.commercialized?\n    p Soon\n"
    untouched = "- if !x\n  p a\n- else\n  p b\n- if !a && b\n  p\n- if !a == b\n  p\n- if !(a || b)\n  p\n- if !!x\n  p\n"
    assert_formats untouched, untouched
  end

  def test_a_negated_if_keeps_its_if_when_the_condition_goes_on_or_binds_looser
    untouched = "- if !x \\\n  && y\n  p a\n- if !foo(1,\n  2) && bar\n  p b\n- if !a..b\n  p d\n" \
      "- if !x in Integer\n  p e\n- if !page.number-1\n  p f\n- if !x; else\n  p g\n- if !name.match?(/[^']+/) || title == 'x'\n  p h\n" \
      "- if !path.match?(/\\(/) && y\n  p i\n- if !x in[1, 2]\n  p j\n- if !q.match?(/\"/) && q.include?(\" \")\n  p k\n" \
      "- if !label.match?(/\\(/) && label.match?(/\\)/)\n  p l\n- if !s.start_with?(?() && s.end_with?(?))\n  p m\n"
    assert_formats untouched, untouched
    assert_formats "- unless foo(1,\n  2)\n  p e\n- unless foo?(a) { b }\n  p d\n- unless headers[\"Turbo-Frame\"]\n  p a\n- unless items[1..].any?(&:x)\n  p b\n- unless t(\"log in now\").empty?\n  p c\n",
      "- if !foo(1,\n  2)\n  p e\n- if !foo?(a) { b }\n  p d\n- if !headers[\"Turbo-Frame\"]\n  p a\n- if !items[1..].any?(&:x)\n  p b\n- if !t(\"log in now\").empty?\n  p c\n"
  end

  def test_the_negated_if_check_steps_over_strings
    escaped_quotes = "x(\"#{"\\\"" * 100_000}\")"
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    refute SuperSlim::Formatter.compound_condition?(escaped_quotes)
    refute SuperSlim::Formatter.compound_condition?(escaped_quotes.tr("\"", "'"))
    assert SuperSlim::Formatter.compound_condition?(escaped_quotes.delete_suffix("\")"))
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at, :<, 1
    assert SuperSlim::Formatter.compound_condition?(%q("#{'"'}" == "#{'"'}"))
    refute SuperSlim::Formatter.compound_condition?(%q(t("it's #1 = a").empty?))
  end

  def test_the_check_takes_a_negated_if_for_the_unless_it_reads_as
    assert same_ruby?("- if !x\n  p\n", "- unless x\n  p\n")
    refute same_ruby?("- if !x == y\n  p\n", "- unless x == y\n  p\n")
    refute same_ruby?("- if !x\n  p\n- else\n  b\n", "- unless x\n  p\n- else\n  b\n")
    refute same_ruby?("- if !x\n  p\n", "- unless y\n  p\n")
  end

  def test_three_ruby_lines_or_more_make_a_ruby_block_and_fewer_do_not
    assert_formats "div\n  ruby:\n    a = 1\n    b = 2\n    c = 3\n\n  p = a\n", "div\n  - a = 1\n  - b = 2\n  - c = 3\n\n  p = a\n"
    assert_formats "- page_title \"Edit\"\n- breadcrumb :form, @contract\np\n", "ruby:\n  page_title \"Edit\"\n  breadcrumb :form, @contract\np\n"
    untouched = "- a = 1\n- b = 2\n- if a\n  p\n- c = 3\nruby:\n  x = [1,\n    2]\n- d = 1 # one\n- e = 2\n- f = 3\n"
    assert_formats untouched, untouched
  end

  def test_ruby_runs_never_leave_lines_the_lint_merges
    assert_formats "ruby:\n  name = plan.name\n  page_title \"\#{name}\"\n  breadcrumb :edit\n",
      "ruby:\n  name = plan.name\n- page_title \"\#{name}\"\n- breadcrumb :edit\n"
    untouched = "ruby:\n  a = 1\n- b = 2 # two\n- c = 3\n"
    assert_formats untouched, untouched
  end

  def test_sets_apart_the_arguments_of_a_call_that_opens_a_block
    assert_wraps %(= form_with model: post,\n    url: posts_path do |form, options|\n  = form.text_field :title\n),
      %(= form_with model: post, url: posts_path do |form, options|\n  = form.text_field :title\n), max_line_length: 40
    assert_wraps %(= render layout: "card",\n    locals: {post:} do\n  p Hello\n), %(= render layout: "card", locals: {post:}\n  p Hello\n)
  end

  def test_wraps_the_output_of_a_tag_after_its_attributes
    assert_wraps %(p(\n  class=classes\n  title="A long title"\n) = format_date \\\n  post.created_at,\n  :long\n),
      %(p class=classes title="A long title" = format_date post.created_at, :long\n)
  end

  def test_respreads_the_output_of_a_tag_after_its_attributes_in_a_layout_slim_cannot_read
    assert_wraps %(p(\n  class=classes\n  title="A long title"\n) = format_date(post.created_at,\n  :long)\n),
      %(p(\n  class=classes\n  title="A long title"\n) = format_date(\n    post.created_at,\n    :long,\n  )\n), max_line_length: 32
  end

  def test_joins_code_spread_over_lines_when_it_fits
    assert_wraps %(= link_to post.title, post_path(post)\n), %(= link_to post.title,\n      post_path(post)\n), max_line_length: 40
    assert_wraps %(= link_to(post.title, post_path(post))\n), %(= link_to(\n    post.title,\n    post_path(post),\n  )\n), max_line_length: 40
    assert_wraps %(= link_to post.title, post_path(post)\n), %(= link_to post.title, \\\n  post_path(post)\n), max_line_length: 40
  end

  def test_joins_the_output_of_a_tag_after_its_attributes_when_it_fits
    assert_wraps %(p class=classes title="A long title" = format_date post.created_at, :long\n),
      %(p(\n  class=classes\n  title="A long title"\n) = format_date \\\n  post.created_at,\n  :long\n), max_line_length: 100
    assert_wraps %(p class=classes title="A long title" = format_date(post.created_at, :long)\n),
      %(p(\n  class=classes\n  title="A long title"\n) = format_date(\n    post.created_at,\n    :long,\n  )\n), max_line_length: 100
  end

  def test_keeps_code_spread_by_hand_when_joining_it_would_comment_out_the_rest
    commented = %(= link_to(\n    post.title, # the title\n    post_path(post),\n  )\n)

    assert_equal %(#{commented}= link_to post.title,\n  post_path(post),\n  class: "btn"\n),
      SuperSlim::Formatter.new(max_line_length: 30).call(%(#{commented}= link_to post.title, post_path(post), class: "btn"\n))
  end

  def test_spreads_the_last_argument_when_what_closes_it_would_pass_the_limit
    assert_wraps %(= link_to(post,\n  data: confirmation(post,\n    counts_by_id[post.id]))\n), %(= link_to(post, data: confirmation(post, counts_by_id[post.id]))\n), max_line_length: 49
  end

  def test_moves_a_block_that_would_pass_the_limit_after_a_backslash
    assert_wraps %(= form_with model: post,\n    url: posts_path \\\n    do |form_builder, options|\n  = form_builder.text_field :title\n),
      %(= form_with model: post, url: posts_path do |form_builder, options|\n  = form_builder.text_field :title\n)
  end

  def test_respreads_code_spread_by_hand
    assert_wraps %(= render Card.new(title: post.title,\n  data: {controller: "a-long-controller",\n    action: "click->a-long-controller#open"})\n),
      %(= render Card.new(\n    title: post.title,\n    data: {\n      controller: "a-long-controller",\n      action: "click->a-long-controller#open",\n    },\n  )\n), max_line_length: 60
    assert_wraps %(= link_to post.title,\n  post_path(post)\n), %(= link_to post.title,\n        post_path(post)\n)
  end

  def test_keeps_code_spread_by_hand_when_the_layout_would_pass_the_limit
    source = %(= render layout: "card",\n  locals: {post: "Alice wrote a long post"}\n  p Hello\n)

    assert_wraps source, source, max_line_length: 50
  end

  def test_respreads_code_spread_by_hand_in_a_layout_slim_cannot_read
    assert_wraps %(= render Card.new(\\\n  title: "Alice wrote a post about Bob",\n  body: post.body)\n),
      %(= render Card.new(\n    title: "Alice wrote a post about Bob",\n    body: post.body,\n  )\n), max_line_length: 50
  end

  def test_keeps_code_spread_by_hand_when_every_layout_passes_the_limit
    source = %(= render "posts/card", post:, title: "Alice",\n  hint: "Alice wrote this post. " \\\n    "Bob read it and wrote a long reply."\n)

    assert_wraps source, source, max_line_length: 40
  end

  def test_spreads_an_argument_that_passes_the_limit_one_element_per_line
    expected = %(= render "posts/card",\n  hint: ["Alice wrote this post.",\n    "Bob read it and replied."].join(" ")\n)

    assert_wraps expected, %(= render "posts/card", hint: ["Alice wrote this post.", "Bob read it and replied."].join(" ")\n), max_line_length: 41
    assert_wraps expected, %(= render "posts/card", hint: ["Alice wrote this post.",\n  "Bob read it and replied."].join(" ")\n), max_line_length: 41
  end

  def test_spreads_a_nested_array_spread_by_hand_one_element_per_line
    expected = %(= form.select :state,\n  collection: [["New", "new"],\n    ["Used", "used"],\n    ["Demo", "demo"]],\n  class: "x"\n)

    assert_wraps expected, %(= form.select :state, collection: [["New", "new"], ["Used", "used"], ["Demo", "demo"]], class: "x"\n), max_line_length: 30
    assert_wraps expected, %(= form.select :state, collection: [["New", "new"], ["Used", "used"],\n    ["Demo", "demo"]], class: "x"\n), max_line_length: 30
  end

  def test_puts_the_arguments_of_new_in_parentheses
    assert_wraps %(= render Card.new(title: post.title)\n), %(= render Card.new title: post.title\n)
    assert_wraps %(= render Card.new(title: post.title) do\n  p Hello\n), %(= render Card.new title: post.title do\n  p Hello\n)
    assert_wraps %(= render Card.new(post, &block)\n), %(= render Card.new post, &block\n), max_line_length: 50
    assert_wraps %(= render Card.new(post, body: body(&block))\n), %(= render Card.new post, body: body(&block)\n), max_line_length: 50
  end

  def test_leaves_alone_what_wrapping_would_change
    [
      %(- first, second = values_of_a_long_list, and_another_one\n),
      %(- first, second = values_of_a_long_list,\n  and_another_one\n),
      %(p.card title="A long title here" Some text\n  continued on the next line\n),
      %(*{tag: tag_name, class: "card", id: "dynamic-identifier"} Dynamic\n),
      %(= link_to post.title, post_path(post) # the post\n),
      %(- if post.published? && post.commentable? && current_user\n  p Hello\n)
    ].each { assert_wraps _1, _1, max_line_length: 20 }
  end

  def test_keeps_the_layout_when_a_wrap_would_change_the_ruby
    assert_equal "p Hello, world\n", formatter_wrapping_into("p Hello,\n  world\n").call("p Hello, world\n")
  end

  def test_keeps_a_wrap_that_only_adds_a_trailing_comma_and_parentheses
    wrapped = "= link_to(\n    post.title,\n    post_path(post),\n  )\n"

    assert_equal wrapped, formatter_wrapping_into(wrapped).call("= link_to post.title, post_path(post)\n")
  end

  def test_refuses_a_wrap_that_moves_an_argument
    source = "= link_to(post.title) + suffix\n"

    assert_equal source, formatter_wrapping_into("= link_to (post.title) + suffix\n").call(source)
    assert_equal source, formatter_wrapping_into("= link_to(\n    post.title + suffix,\n  )\n").call(source)
  end

  def test_refuses_a_wrap_that_changes_a_number
    source = "= limit 1, 2.5\n"

    assert_equal source, formatter_wrapping_into("= limit(\n    2,\n    1.5,\n  )\n").call(source)
  end

  def test_refuses_a_wrap_that_renames_a_variable
    source = "- @title = post.title\n"

    assert_equal source, formatter_wrapping_into("- @name = post.title\n").call(source)
  end

  def test_refuses_a_wrap_of_a_template_that_does_not_compile
    source = %(p id="a" id="b" Hello, world\n)

    assert_equal source, formatter_wrapping_into(%(p id="a" id="b" Hello,\n  world\n)).call(source)
  end

  def test_wraps_a_template_that_yields
    assert_wraps %(= render "card",\n  body: yield(post)\n), %(= render "card", body: yield(post)\n)
  end

  def test_wraps_an_argument_that_is_an_if_expression
    assert_wraps %(= submit_button :save,\n  if post.persisted? then "Save" else "Add" end\n),
      %(= submit_button :save, if post.persisted? then "Save" else "Add" end\n)
  end

  def test_turns_a_literal_id_or_class_into_shortcuts
    assert_wraps %(form#search action="/search"\n), %(form id="search" action="/search"\n), max_line_length: 120
    assert_wraps %(li.card.shadow id=dom_id(post)\n), %(li id=dom_id(post) class="card shadow"\n), max_line_length: 120
    assert_wraps %(.card.shadow\n), %(div class="card shadow"\n), max_line_length: 120
    assert_wraps %(a.link#home> href="/" Home\n), %(a.link> id="home" href="/" Home\n), max_line_length: 120
    assert_wraps %(p id="post-\#{post.id}" class=classes\n), %(p id="post-\#{post.id}" class=classes\n), max_line_length: 120
  end

  def test_drops_a_class_named_twice
    assert_wraps %(.p-3.border\n  p Hello\n), %(.p-3.border.p-3\n  p Hello\n), max_line_length: 120
  end

  def test_orders_attributes_by_what_they_say
    assert_wraps %(input.form-control type="number" name="quantity" data-action="change->cart#update" aria-label=label\n),
      %(input aria-label=label data-action="change->cart#update" type="number" name="quantity" class="form-control"\n), max_line_length: 120
  end

  def test_writes_attributes_without_delimiters_when_they_fit
    assert_wraps %(fieldset data-flow="accessories"\n  legend Title\n), %(fieldset{data-flow="accessories"}\n  legend Title\n), max_line_length: 120
    assert_wraps %(button.btn type="button" data-action="modal#close"\n), %(button.btn {\n  type="button"\n  data-action="modal#close"\n}\n), max_line_length: 120
  end

  def test_leaves_attributes_alone_when_their_order_or_delimiters_matter
    [
      %(input(type="checkbox" checked)\n),
      %(div *attributes class="card" id="main"\n),
      %(*{tag: tag_name, class: "card"} Dynamic\n),
      %(p(title="A") role=main\n),
      %(p class=classes class="card"\n),
      %(p class=" " Hello\n),
      %(.card class="card shadow"\n)
    ].each { assert_wraps "#{_1}.p-3\n", "#{_1}.p-3.p-3\n", max_line_length: 120 }
  end

  def test_joins_back_only_the_attributes_of_a_tag
    [%(/ Disabled until (\n  the API ships\n  )\n), %(| Call us (\n  9am to 5pm\n  )\n)].each do
      assert_wraps "#{_1}.p-3\n", "#{_1}.p-3.p-3\n", max_line_length: 120
    end
  end

  def test_spreads_attributes_whose_opening_line_fits_the_limit
    assert_wraps %(abcdefgh(\n  title="aaaaaaaaaaaaaa"\n)\n), %(abcdefgh title="aaaaaaaaaaaaaa"\n), max_line_length: 10
  end

  def test_reads_tailwind_shortcuts_whole
    formatter = SuperSlim::Formatter.new(max_line_length: 120, tailwind_classes: true)

    assert_equal ".py-1.5.py-1\n.w-1/2.w-1\n.p-3\n", formatter.call(".py-1.5.py-1\n.w-1/2.w-1\n.p-3.p-3\n")
  end

  def test_refuses_a_wrap_that_changes_the_order_of_classes
    source = "div class=\"b a\" Hello\n"

    assert_equal source, formatter_wrapping_into(".a.b Hello\n").call(source)
  end

  private

  def assert_formats(expected, source)
    assert_equal expected, SuperSlim::Formatter.call(source)
    assert_equal expected, SuperSlim::Formatter.call(expected)
  end

  def same_ruby?(template, other_template)
    formatter = SuperSlim::Formatter.new
    rubies = [template, other_template].map { formatter.send(:parsed_ruby, formatter.send(:compiled_code, formatter.send(:parsed_template, _1).first)) }
    formatter.send(:same_ruby?, *rubies)
  end

  def formatter_wrapping_into(wrapped)
    formatter = SuperSlim::Formatter.new(max_line_length: 10)
    formatter.instance_variable_set(:@line_wrapper, ->(*) { wrapped })
    formatter
  end

  def assert_wraps(expected, source, max_line_length: 30, attribute_delimiters: "()")
    formatter = SuperSlim::Formatter.new(max_line_length:, attribute_delimiters:)

    assert_equal expected, formatter.call(source)
    assert_equal expected, formatter.call(expected)
    # Brakeman reads templates with Slim: it must read the same code, not a continuation line as a tag.
    assert_equal code_of(SuperSlim::Parser.new.call(expected)), slim_code_of(Slim::Parser.new.call(expected)), "Slim reads otherwise:\n#{expected}"
  end

  def code_of(nodes)
    Array(nodes).flat_map do |node|
      case node
      when SuperSlim::AST::Output, SuperSlim::AST::Control then [node.code, *code_of(node.children)]
      when SuperSlim::AST::Tag then code_of(node.content)
      when Struct then node.members.flat_map { code_of(node[_1]) if node[_1].is_a?(Array) }.compact
      else []
      end
    end
  end

  def slim_code_of(sexp)
    return [] unless sexp.is_a?(Array)
    return [sexp[3], *slim_code_of(sexp[4])] if sexp[0..1] == [:slim, :output]
    return [sexp[2], *slim_code_of(sexp[3])] if sexp[0..1] == [:slim, :control]

    sexp.flat_map { slim_code_of(_1) }
  end
end
