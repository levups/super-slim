# frozen_string_literal: true

require "minitest/autorun"
require "super_slim"
require "super_slim/linter"

class LinterTest < Minitest::Test
  def test_layout_rules
    assert_offenses ["Indentation:2", "TrailingWhitespace:2", "ControlStatementSpacing:3", "RedundantDiv:4", "EmptyLines:6"],
      "ul\n   li \n-x = 1\ndiv.card\n\n\np\n"
  end

  def test_trailing_whitespace_that_renders_is_not_to_be_removed
    source = %(p Posts \n<em>Posts</em> \np title="Posts \n  and comments" \nli \n)
    messages = SuperSlim::Linter.new.call("show.html.slim", source).map { |offense| "#{offense.lineno}: #{offense.message}" }

    renders = "Trailing whitespace renders: write it with `'` or `>` instead"
    assert_equal ["1: #{renders}", "2: #{renders}", "3: #{renders}", "4: Remove trailing whitespace", "5: Remove trailing whitespace"], messages
  end

  def test_final_newline
    assert_offenses ["TrailingBlankLines:1"], "p"
    assert_offenses ["TrailingBlankLines:2"], "p\n\n"
  end

  def test_slim_lint_rules
    assert_offenses ["CommentControlStatement:1", "EmptyControlStatement:2", "TagCase:3"], "- # note\n-\nDIV\n"
    assert_offenses ["ConsecutiveControlStatements:1"], "- a = 1\n- b = 2\n- c = 3\n"
    assert_offenses [], "- # rubocop:disable Style/Foo\n"
  end

  def test_html_and_accessibility_rules
    source = <<~SLIM
      img src="/a.webp"
      img src="/b.webp" alt=""
      iframe src="/map"
      a.nav Home
      a href="/"
        a href="/x" Nested
      div tabindex="2"
      input disabled="disabled"
      div role="buton" aria-labeledby="x"
      p#main
      p#main
    SLIM
    assert_offenses ["ImageAlt:1", "IframeTitle:3", "AnchorHref:4", "NestedLinks:6", "PositiveTabindex:7",
      "BooleanAttributeValue:8", "AriaRole:9", "AriaAttribute:9", "DuplicateId:11"], source
  end

  def test_anchor_href_reports_placeholders_for_a_click_handler
    source = %(a href="#" Add\na href=" JavaScript:void(0)" Add\na href="#comments" Comments\na href=path Edit\n)
    messages = SuperSlim::Linter.new.call("show.html.slim", source).map { |offense| "#{offense.lineno}: #{offense.message}" }
    assert_equal ["1: `href=\"#\"` goes nowhere: use a `button` for actions",
      "2: A `javascript:` URL goes nowhere: use a `button` for actions"], messages
  end

  def test_inline_event_handlers
    linter = SuperSlim::Linter.new({"InlineEventHandlers" => {"enabled" => true}})
    source = %(select name="sort" onchange="this.form.requestSubmit()"\nbutton onclick=handler type="button" data-onclick=1 Go\n)
    assert_equal [1, 2], linter.call("show.html.slim", source).select { _1.rule == "InlineEventHandlers" }.map(&:lineno)
    assert_equal "Move the `onchange` handler to JavaScript: a strict Content Security Policy blocks it", linter.call("show.html.slim", source).first.message
    assert_equal [[2, "UnsafeJavaScriptAttribute"]], SuperSlim::Linter.new.call("show.html.slim", source).map { [_1.lineno, _1.rule] }
  end

  def test_unsafe_javascript_attribute_flags_ruby_that_reaches_javascript_unencoded
    source = <<~'SLIM'
      a onclick="go('#{post.title}')" href="/posts" Go
      button onclick=handler type="button" Go
      a href="javascript:go(#{post.id})" Go
      button onclick="go(#{post.to_json}, #{page.to_i})" onClick=nil type="button" Go
      button onclick="go(1)" onmouseover=("hint()") type="button" Go
      a href="/posts/#{post.id}" title="#{post.title}" Go
      a onClick="go('#{json_escape(post.title)}')" onfocus="go('#{j(post.title) + x}')" href="/posts" Go
    SLIM
    offenses = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "UnsafeJavaScriptAttribute" }
    assert_equal [1, 2, 3, 7, 7], offenses.map(&:lineno)
    assert_equal "Ruby in `onclick` runs as JavaScript, which HTML escaping does not protect: pass it through `to_json`, or move the handler to JavaScript", offenses.first.message
    assert_match "Ruby in a `javascript:` URL", offenses[2].message
  end

  def test_unsafe_script_interpolation_flags_ruby_written_into_javascript
    linter = SuperSlim::Linter.new({"UnsafeScriptInterpolation" => {"enabled" => true}})
    source = <<~'SLIM'
      javascript:
        var title = "#{post.title}";
        var post = #{{post.to_json}};
        var options = #{options.to_json};
        var count = #{posts.size.to_i};
        var raw = #{{post.title}};
      script
        | var id = #{post.id};
      p = "#{post.title}"
      script type="text/template"
        | <p>#{post.title}</p>
      script
        | var post = #{{post.to_json}}; var quoted = #{{j post.title}};
    SLIM
    messages = linter.call("show.html.slim", source).select { _1.rule == "UnsafeScriptInterpolation" }.map { "#{_1.lineno}: #{_1.message}" }
    assert_equal ["2: `\#{}` in JavaScript writes HTML entities into strings and lets code through outside them: write `\#{{ value.to_json }}`",
      "4: `\#{}` renders the quotes of `to_json` as `&quot;`: write `\#{{options.to_json}}`",
      "6: `\#{{}}` writes Ruby into JavaScript as it is: write `\#{{ value.to_json }}`",
      "8: `\#{}` in JavaScript writes HTML entities into strings and lets code through outside them: write `\#{{ value.to_json }}`",
      "13: `\#{{}}` writes Ruby into JavaScript as it is: write `\#{{ value.to_json }}`"], messages
    assert_empty SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "UnsafeScriptInterpolation" }
    unescaped = SuperSlim::Linter.new({"UnescapedOutput" => {"enabled" => true}}).call("show.html.slim", source).select { _1.rule == "UnescapedOutput" }
    # A `javascript:` block reports its text on its own line: only `#{{post.title}}` and `#{{j post.title}}` count.
    assert_equal [1, 13], unescaped.map(&:lineno)
  end

  def test_script_nonce_flags_scripts_a_nonce_policy_blocks
    linter = SuperSlim::Linter.new({"ScriptNonce" => {"enabled" => true}})
    source = <<~SLIM
      script src="/a.js"
      script type="module" nonce=content_security_policy_nonce src="/b.js"
      script type="application/ld+json" = json
      script*attributes
      script nonce=true src="/c.js"
      javascript:
        start()
      javascript nonce=content_security_policy_nonce:
        start()
      = javascript_include_tag "application"
      = javascript_include_tag "application", nonce: true
    SLIM
    messages = linter.call("show.html.slim", source).select { _1.rule == "ScriptNonce" }.map { "#{_1.lineno}: #{_1.message}" }
    assert_equal ["1: A Content Security Policy with nonces blocks this script: give it `nonce=content_security_policy_nonce`",
      "5: A Content Security Policy with nonces blocks this script: give it `nonce=content_security_policy_nonce`",
      "6: A Content Security Policy with nonces blocks this block: write `javascript nonce=content_security_policy_nonce:`",
      "10: A Content Security Policy with nonces blocks this script: pass `nonce: true` to `javascript_include_tag`"], messages
  end

  def test_duplicate_attribute_flags_what_slim_refuses_to_compile
    source = %(a href="/a" href=path Go\n#menu id="nav"\np.a class="b" class=c Hi\ndiv data=x data=y\na href=f href="/b" *attrs Go\n)
    messages = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "DuplicateAttribute" }.map { "#{_1.lineno}: #{_1.message}" }
    assert_equal ["1: `href` is given twice: Slim fails with “Multiple href attributes specified”",
      "2: `id` is given twice: Slim fails with “Multiple id attributes specified”"], messages
  end

  def test_nested_forms_flags_forms_and_form_helpers_inside_a_form
    source = <<~SLIM
      form action="/a"
        form action="/b"
        = button_to "Delete", path
      = form_with model: post do |f|
        .actions
          = button_to("Archive", archive_path)
      = button_to "Delete", path
      form action="/c"
        template
          form action="/d"
    SLIM
    messages = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "NestedForms" }.map { "#{_1.lineno}: #{_1.message}" }
    assert_equal ["2: A form inside a form: browsers drop the inner `form`, and its fields submit with the outer one",
      "3: `button_to` renders a form, inside another form: browsers drop it, and its button submits the outer one",
      "6: `button_to` renders a form, inside another form: browsers drop it, and its button submits the outer one"], messages
  end

  def test_block_in_paragraph_flags_what_closes_the_paragraph_once
    source = <<~SLIM
      p
        | Intro
        ul
          li One
        div
      p
        button type="button"
          div Inside the button
        a href="/" = icon
        p Nested
      p
        span
          section Deep
        search
    SLIM
    lines = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "BlockInParagraph" }.map(&:lineno)
    assert_equal [3, 5, 10, 13, 14], lines
    assert_empty SuperSlim::Linter.new.call("feed.atom.slim", "p\n  div Text\n").select { _1.rule == "BlockInParagraph" }
    assert_equal "Browsers close the `p` before this `ul`, and leave the rest outside it: make the paragraph a `div`",
      SuperSlim::Linter.new.call("show.html.slim", source).find { _1.rule == "BlockInParagraph" }.message
  end

  def test_details_summary
    source = %(details\n  p Text\ndetails\n  / Notes\n  summary Notes\ndetails\n  = render "summary"\ndetails open=true\ndetails\n  p Text\n  summary Later\n)
    lines = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "DetailsSummary" }.map(&:lineno)
    assert_equal [1, 8], lines
  end

  def test_aria_hidden_focusable
    source = <<~SLIM
      button.close aria-hidden="true" type="button" ×
      a href="/" aria-hidden="true" Home
      i.icon tabindex="0" aria-hidden="true"
      i.icon aria-hidden="true"
      a aria-hidden="true" Anchor
      input type="hidden" aria-hidden="true"
      button aria-hidden="true" tabindex="-1" type="button" ×
      button aria-hidden="true" disabled=true type="button" ×
      input aria-hidden="true"
      span tabindex="" aria-hidden="true"
      a href="/" disabled=true aria-hidden="true" Home
      input type=field_type aria-hidden="true"
    SLIM
    offenses = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "AriaHiddenFocusable" }
    assert_equal [1, 2, 3, 9, 11], offenses.map(&:lineno)
    assert_equal "`aria-hidden` hides this `button` from screen readers, not from the keyboard: remove it, or the element from the tab order", offenses.first.message
  end

  def test_svg_accessible_name
    source = <<~SLIM
      svg viewBox="0 0 24 24"
        path d="M4 12h16"
      svg aria-hidden="true"
      svg aria-label="Logo"
      svg role="img"
        title Logo
      svg role="presentation"
      svg*attributes
      svg aria-hidden=true
      svg title="Logo"
      svg aria-label=""
      svg aria-hidden="TRUE" role="img"
      svg role="NONE"
    SLIM
    assert_equal [1, 10, 11], SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "SvgAccessibleName" }.map(&:lineno)
    assert_empty SuperSlim::Linter.new.call("icon.svg.slim", source).select { _1.rule == "SvgAccessibleName" }
  end

  def test_empty_heading
    source = %(h2\nh3 Title\nh4 = title\nh2#total\nh2 data-modal-target="title"\nh1\n  / Nothing yet\nh5 aria-hidden="true"\nh2 aria-label="Totals"\n)
    offenses = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "EmptyHeading" }
    assert_equal [1, 6], offenses.map(&:lineno)
    assert_equal "An empty `h2` is announced as a heading with nothing to say: give it text, or remove it", offenses.first.message
  end

  def test_autofocus_is_off_by_default
    source = %(input autofocus=true\ninput autofocus="autofocus"\ninput autofocus=false\ninput(autofocus)\ninput autofocus=(nil)\ndialog\n  input autofocus=true\n)
    linter = SuperSlim::Linter.new({"Autofocus" => {"enabled" => true}})
    assert_equal [1, 2, 4], linter.call("show.html.slim", source).select { _1.rule == "Autofocus" }.map(&:lineno)
    assert_empty SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "Autofocus" }
  end

  def test_generic_link_text_is_off_by_default
    source = <<~SLIM
      a href="/plans" Click here.
      = link_to "Read more", post_path(post)
      = link_to("here", plans_path)
      a href="/plans" Compare our plans
      = link_to "More", post_path(post) do
        | ignored
      a href="/plans" aria-label="Compare plans" More
      = link_to t(".more"), post_path(post)
      = link_to "More", post_path(post), aria: { label: "More about the post" }
    SLIM
    linter = SuperSlim::Linter.new({"GenericLinkText" => {"enabled" => true}})
    offenses = linter.call("show.html.slim", source).select { _1.rule == "GenericLinkText" }
    assert_equal [1, 2, 3], offenses.map(&:lineno)
    assert_equal "`Click here.` says nothing once a screen reader lists the links: name where the link goes", offenses.first.message
    assert_empty SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "GenericLinkText" }
  end

  def test_turbo_permanent_id
    source = %(#cart data-turbo-permanent=true\n.cart data-turbo-permanent=true\n.cart data-turbo-permanent=true id=cart_id\n.cart*attrs data-turbo-permanent=true\n) +
      %(.cart data-turbo-permanent=false\n.cart data={turbo_permanent: true}\n.cart data={turbo_permanent: false}\n)
    offenses = SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "TurboPermanentId" }
    assert_equal [2, 6], offenses.map(&:lineno)
  end

  def test_rails_ujs_attributes_is_off_by_default
    source = <<~SLIM
      a href="/x" data-confirm="Sure?" data-method="delete" X
      = link_to "Delete", post_path(post), method: :delete, data: { confirm: "Sure?" }
      = button_to "Delete", post_path(post), method: :delete, data: { turbo_confirm: "Sure?" }
      = form_with model: post, remote: true do |f|
        = f.submit "Save", data: { disable_with: "Saving…" }
      a data=({confirm: "x"}) href="/" X
      = link_to "Delete", post_path(post), "data-confirm" => "Sure?"
      = link_to "Show", post_path(post), data: { turbo_method: :delete }
      = form_for post, remote: true do |f|
        = f.submit "Save", data: { disable_with: false }
      = form_with model: post, local: false do |f|
        = f.button "Save", data: { disable_with: "Saving…" }
      = link_to "Delete", post_path(post), { method: :delete }
      = link_to "Show", post_path(post), remote: false
    SLIM
    linter = SuperSlim::Linter.new({"RailsUjsAttributes" => {"enabled" => true}})
    messages = linter.call("show.html.slim", source).select { _1.rule == "RailsUjsAttributes" }.map { "#{_1.lineno}: #{_1.message[/`[^`]+`/]}" }
    assert_equal ["1: `data-confirm`", "1: `data-method`", "2: `data-method`", "2: `data-confirm`",
      "5: `data-disable-with`", "6: `data-confirm`", "7: `data-confirm`", "9: `data-remote`", "11: `data-remote`",
      "12: `data-disable-with`", "13: `data-method`"], messages
    assert_equal "`data-remote` is for Rails UJS, which Turbo ignores: remove it, since Turbo submits every form with fetch",
      linter.call("show.html.slim", source).find { _1.message.include?("data-remote") }.message
    assert_empty SuperSlim::Linter.new.call("show.html.slim", source).select { _1.rule == "RailsUjsAttributes" }
  end

  def test_string_output_inline_after_a_tag
    linter = SuperSlim::Linter.new
    messages = linter.call("show.html.slim", %(span.note = "(estimate)"\nspan = "Hello"\np\n  = "(alone)"\n)).map(&:message)
    assert_equal ["Write the text `| (estimate)` on its own line, under the tag: inline, Slim would read it as attributes or a tag",
      "Write the text `| Hello` instead of outputting a string",
      "Write the text `| (alone)` instead of outputting a string"], messages
  end

  def test_zero_width_characters
    assert_offenses ["Zwsp:1", "Zwsp:2"], "p Hello\u200Bworld\np Join\u200Ded\n"
    assert_offenses [], "\uFEFFp Byte order mark\np Black cat 🐈\u200D⬛, coder 👩🏻\u200D💻, flag 🏳\uFE0F\u200D🌈\n"
    assert_offenses ["Zwsp:1", "Zwsp:2", "Zwsp:3"], "p Cat 🐈\u200C⬛\np Joiner after 😀\u200D\np Space 😀\u200B😀\n"
  end

  def test_same_id_in_two_branches_is_not_a_duplicate
    assert_offenses [], "- if x\n  p#main\n- else\n  p#main\n"
  end

  def test_unnecessary_ruby
    assert_offenses ["UnnecessaryInterpolation:1", "UnnecessaryStringOutput:2", "UnnecessaryInterpolation:4"], "| \#{title}\n= \"Hello\"\n= \" \"\nh1 \#{title}\n"
  end

  def test_unnecessary_ruby_suggests_what_renders_the_same
    source = "\uFEFF=< \"z\"\np\n  =< \"a\"\n  => \"b\"\n  =<> \"c\"\n  ' \#{d}\n  |< \#{e}\np =< \"f\"\np(class=\"x\"\n  id=\"y\") => \"f\"\n"
    messages = SuperSlim::Linter.new.call("show.html.slim", source).map { "#{_1.lineno}: #{_1.message[/`[^`]+`/]}" }

    assert_equal ["1: `|  z`", "3: `|  a`", "4: `' b`", "5: `'  c`", "6: `=> d`", "7: `=< e`"], messages
    under_the_tag = SuperSlim::Linter.new.call("show.html.slim", "p = \"g=1\"\np = \": h\"\n").map(&:message)
    assert_equal ["Write the text `| g=1` on its own line, under the tag: inline, Slim would read it as attributes or a tag",
      "Write the text `| : h` on its own line, under the tag: inline, Slim would read it as attributes or a tag"], under_the_tag
  end

  def test_unnecessary_interpolation_of_code_holding_braces
    messages = SuperSlim::Linter.new.call("show.html.slim", "p \#{tags.map { |tag| tag.name }.join}\np \#{{raw}}\np \#{ }\n").map(&:message)

    assert_equal ["Write `= tags.map { |tag| tag.name }.join` instead of interpolating it alone"], messages
  end

  def test_instance_variables_in_partials_only
    assert_offenses ["InstanceVariables:1"], "p = @user.name\n", path: "app/views/_card.html.slim"
    assert_offenses [], "p = @user.name\n", path: "app/views/show.html.slim"
  end

  def test_instance_variables_wherever_a_partial_holds_ruby
    source = <<~'SLIM'
      p Hello #{@user.name}
      a href="/users/#{@user.id}" title=@title Profile
      <b>#{@count}</b>
      ruby:
        name = "Alice"
        role = @role
      = link_to "@alice", "https://cdn.example.com/npm/@scope/package"
      = render "card",
        post: @post,
        author: @author, editor: @editor
      /! Rendered for #{@reader}
      javascript nonce=@nonce:
        track("#{@event}")
      p title=@title = @title
    SLIM
    messages = SuperSlim::Linter.new.call("_card.html.slim", source).select { _1.rule == "InstanceVariables" }
      .map { |offense| "#{offense.lineno}: #{offense.message[/@\w+/]}" }

    assert_equal ["1: @user", "2: @user", "2: @title", "3: @count", "6: @role", "9: @post", "10: @author", "11: @reader", "12: @nonce",
      "12: @event", "14: @title"], messages
  end

  def test_an_at_sign_without_a_name_is_no_instance_variable
    source = "= form_for(@<%= singular_table_name %>) do |form|\n  = form.input @field\n"
    messages = SuperSlim::Linter.new.call("_form.html.slim", source).select { _1.rule == "InstanceVariables" }
      .map { |offense| "#{offense.lineno}: #{offense.message}" }

    assert_equal ["2: Pass `@field` to the partial as a local"], messages
  end

  def test_unused_locals
    assert_offenses ["UnusedLocals:1"], "/# locals: (post:, form:)\n\nh2 = post.title\n", path: "_card.html.slim"
    read_everywhere = <<~SLIM
      /# locals: (post:, form:, title: post.name, tags: [], note: nil, author: nil)

      h2 title=title = render "card", form:
      p class="\#{tags.join(" ")}" \#{note} text
      ruby:
        name = author
    SLIM
    assert_offenses [], read_everywhere, path: "_card.html.slim"
    assert_offenses ["UnusedLocals:1"], "/# locals: (post:)\n\n= render \"card\", post: 1\n", path: "_card.html.slim"
    assert_offenses [], "/# locals: (post:)\n\n= local_assigns[:post]\n", path: "_card.html.slim"
    assert_offenses ["Zwsp:3"], "/# locals: (café:)\nruby:\n  \uFEFF# encoding: us-ascii\n  x = café\n", path: "_card.html.slim"
  end

  def test_unused_locals_reads_ruby_wherever_the_partial_holds_it
    read_everywhere = <<~'SLIM'
      /# locals: (tags:, title:, links:, nonce:, reader:)

      <h1>#{title}</h1>
      p Tagged #{tags.map { |tag| tag.name }.join(", ")}
      a href="#{links.fetch({rel: "next"})}" Next
      javascript nonce=nonce:
        start()
      /! Rendered for #{reader}
    SLIM
    assert_offenses [], read_everywhere, path: "_card.html.slim"
    assert_offenses [], "/# locals: (class: nil)\n\np class=binding.local_variable_get(:class) Text\n", path: "_card.html.slim"
  end

  def test_database_queries
    linter = SuperSlim::Linter.new({"DatabaseQueries" => {"enabled" => true}})
    source = <<~SLIM
      - if post.comments.where(approved: true).exists?
        = render post.comments.where(approved: true)
      ul
        - Tag.order(:name).each do |tag|
          li = tag.name
      p = items.first
      ruby:
        count = 1

        latest = Admin::Post.last
      p title="\#{Post.find(1).title}"
      <b>\#{Post.count}</b>
      p \#{Post.where({draft: true}).size} drafts
      p = Date::DAYNAMES.index(Post::STATES.first)
      p = MAX_SIZES.last
      p = Admin::ROLES.find { _1.start_with?("a") }
      p = Post::RÉSUMÉS.first
      p = Post::IDS.first
      p = Post::STATES.where(large: true)
      p = FAQ.all.size
      p = RSVP.count + ::RSVP.count
      p = Admin::FAQ.count
      p = Post::STATES.order(:name) + Admin::FAQ.order(:position)
      p = Post::STATES.find(1) + Post::STATES.sum(:amount) + Post::STATES.sum(:"\#{currency}_cents")
      p = Post::STATES.find { _1 } + Post::STATES.sum + Post::STATES.sum { _1.amount }
      ruby:
        state = Post:: # the first one
          STATES.first
    SLIM
    messages = linter.call("show.html.slim", source).map { |offense| "#{offense.lineno}: #{offense.message.split(" quer").first}" }
    assert_equal ["1: `where`, `exists?`", "2: `where`", "4: `Tag.order`", "10: `Admin::Post.last`", "11: `Post.find`", "12: `Post.count`",
      "13: `Post.where`", "19: `Post::STATES.where`", "20: `FAQ.all`", "21: `RSVP.count`, `::RSVP.count`",
      "23: `Post::STATES.order`, `Admin::FAQ.order`", "24: `Post::STATES.find`, `Post::STATES.sum`"], messages
    assert_empty SuperSlim::Linter.new.call("show.html.slim", source)
    assert_equal ["DatabaseQueries"], linter.call("show.html.slim", "p = Post::.count\n").map(&:rule)
    iso_8859_1 = "ruby:\n  # encoding: iso-8859-1\n  x = Post::RÉSUMÉS.first\n  y = Post::RÉSUMÉS.where(a: 1)\n"
    assert_equal ["`Post::RÉSUMÉS.where` queries"], linter.call("show.html.slim", iso_8859_1).map { _1.message.split(" the").first }
  end

  def test_database_queries_read_methods
    linter = SuperSlim::Linter.new({"DatabaseQueries" => {"enabled" => true}})
    source = <<~SLIM
      p = Post.first! + post.comments.first!
      p = post.comments.average(:rating)
      p = Post.preload(:author) + Post.eager_load(:tags) + Post.distinct
      p = Post.take + Post.take(3) + Post::IDS.take
      p = Post.sole
      p = items.take(3) + Post::IDS.take(3) + Post::IDS.sole + stats.average
      p = Post.last! + Post.take! + post.comments.find_sole_by(author:)
      p = @posts.pluck(:title) + post.comments.pick(:id) + @posts.pluck("title", :id) + @posts.select(&:draft?).pluck(:id)
      p = Post.pluck(:title) + Admin::Post.pick(:id) + Post::STATES.pluck(:name)
      p = @posts.pluck("authors.name") + post.comments.pick(Arel.sql("COUNT(*)"))
      p = Post.published.pluck(:title) + Current.user.posts.pick(:id)
      p = @posts.pick("\\xff")
      p = Tag.popular.order(:name).pluck(:name) + Post.published.recent.pick(:id)
      p = @posts.order(:title).pluck(:id)
    SLIM
    messages = linter.call("show.html.slim", source).map { |offense| "#{offense.lineno}: #{offense.message.split(" quer").first}" }
    assert_equal ["1: `Post.first!`", "2: `average`", "3: `Post.preload`, `Post.eager_load`, `Post.distinct`",
      "4: `Post.take`, `Post::IDS.take`", "5: `Post.sole`", "7: `Post.last!`, `Post.take!`, `find_sole_by`",
      "9: `Post.pluck`, `Admin::Post.pick`, `Post::STATES.pluck`", "10: `pluck`, `pick`", "11: `pluck`, `pick`", "12: `pick`",
      "13: `Tag.popular.order`, `pluck`, `pick`", "14: `pluck`"], messages
  end

  def test_database_queries_pluck_on_a_relation_the_template_narrows
    linter = SuperSlim::Linter.new({"DatabaseQueries" => {"enabled" => true}})
    source = <<~SLIM
      - @orders.each do |order|
        p = order.items.pick(:id) + line_item.order.items.pluck(:id)
        p = user.group.posts.pluck(:id) + @posts.select { |post| post.draft? }.pluck(:id)
      p = @posts.reverse_order.pluck(:id)
      p = @posts.left_outer_joins(:author).pick(:id)
      p = @posts.merge(Post.published).pluck(:id)
      p = @posts.select(:id, :title).pluck(:id)
      p = (Post.published).pluck(:id) + (@posts.order(:title)).pick(:id)
      p = @posts.annotate("list").pluck(:id) + @posts.create_with(draft: true).pick(:id)
      p = (@posts.presence || Post.published).pluck(:id)
      p = @posts.ids + self.posts.pluck(:id) + (@posts).pick(:id) + (@posts.to_a - hidden).pluck(:id)
      p = @posts.order(:title).ids
      p = @posts.excluding(@post).pluck(:id) + @posts.reset.pick(:id) + @posts.in_order_of(:status, %w[a b]).ids
      p = @post.class.pluck(:title) + @posts.klass.pick(:id) + @posts.where(draft: true).pluck(:id)
      p = @posts.page(2).ids + @posts.dup.pluck(:id) + post.comments.scope.pick(:id)
      p = Report.calculate(params).pluck(:id) + where(draft: true).pluck(:id) + find_by(id: 1).comments.ids
      p = @posts.find(params[:id]).comments.pluck(:id) + @q.result.ids + @posts.find { _1.draft? }.comments.pick(:id)
      p = @posts.accessible_by(current_ability).pluck(:id)
      p = @posts.find_signed(token).comments.ids + @author.posts.find_by_slug!(slug).comments.pluck(:id)
      p = @posts.find_or_initialize_by(slug: slug).comments.ids + @posts.first_or_create.comments.pick(:id)
      p = @post.comments.first!.replies.ids + @posts.take!.comments.pick(:id)
      p = @posts.pick("1")
      p = @posts.where(draft: true).pluck(:id)
      p = Report.calculate(params).pluck(:id)
      p = @posts.with_attached_cover.pluck(:id) + @posts.with_rich_text_body_and_embeds.ids
      p = @posts.with_all_rich_text.pick(:id)
      p = @comment.commentable_type.constantize.pluck(:title) + params[:type].safe_constantize.ids
      p = @post.images.with_all_variant_records.ids + @blobs.unattached.pick(:id)
      ruby:
        ids = @posts.map { |post| post.comments.pick(:id) } + @posts.map { _1.comments.pick(:id) }
        ids = @posts.map { it.comments.pick(:id) }
    SLIM
    messages = linter.call("show.html.slim", source).map { |offense| "#{offense.lineno}: #{offense.message.split(" quer").first}" }
    assert_equal ["4: `pluck`", "5: `pick`", "6: `pluck`", "7: `pluck`", "8: `pluck`, `pick`", "9: `pluck`, `pick`",
      "10: `pluck`", "12: `ids`", "13: `pluck`, `pick`, `ids`", "14: `pluck`, `pick`, `where`",
      "15: `ids`, `pluck`, `pick`", "16: `pluck`, `ids`", "17: `pluck`, `ids`", "18: `pluck`",
      "19: `ids`, `pluck`", "20: `ids`, `pick`", "22: `pick`", "23: `where`", "24: `pluck`",
      "25: `pluck`, `ids`", "26: `pick`", "27: `pluck`, `ids`", "28: `ids`, `pick`"], messages
  end

  def test_database_queries_names_the_constant_as_written_in_code
    linter = SuperSlim::Linter.new({"DatabaseQueries" => {"enabled" => true}, "Zwsp" => {"enabled" => false}})
    source = <<~SLIM
      ruby:
        count = Post:: # the posts
          Comment.count
        roots = ::Post::
          Comment.where(parent: nil)
        replies = record.class::Comment.where(a: 1)
        own = self::Comment.where(a: 1)
    SLIM
    messages = linter.call("show.html.slim", source).map { _1.message.split(" quer").first }
    assert_equal ["`Post::Comment.count`", "`::Post::Comment.where`", "`where`", "`self::Comment.where`"], messages

    ["# encoding: us-ascii", "# encoding: euc-jp", "# encoding : us-ascii", "#\t-*- coding : euc-jp -*-", "# coding\v: us-ascii",
      "# -*- coding: utf-8; coding: us-ascii -*-", "#!/usr/bin/env ruby\n  # encoding: euc-jp", "\uFEFF# encoding: us-ascii",
      "\uFEFF#!/usr/bin/env ruby\n  # encoding: euc-jp"].each do |comment|
      source = "ruby:\n  #{comment}\n  x = Café::Été.count\n  y = Café.where(a: 1)\n"
      messages = linter.call("show.html.slim", source).map { _1.message.split(" quer").first }
      assert_equal ["`Café::Été.count`", "`Café.where`"], messages, comment
    end
    vim = "ruby:\n  # vim: set fileencoding=us-ascii :\n  x = Café.count\n"
    assert_equal ["`Café.count`"], linter.call("show.html.slim", vim).map { _1.message.split(" quer").first }
    variable = "ruby:\n  # encoding: euc-jp\n  x = @café\n"
    assert_equal ["Pass `@café` to the partial as a local"], SuperSlim::Linter.new.call("cafés/_card.html.slim", variable).map(&:message)
  end

  def test_database_queries_through_scopes_and_other_reads
    linter = SuperSlim::Linter.new({"DatabaseQueries" => {"enabled" => true}})
    source = <<~SLIM
      p = Post.published.count
      p = Post.group(:author_id).count.size
      p = post.comments.async_count.value
      p = post.comments.order(:id).ids.size
      - Post.find_by_sql(sql).each do |row|
        p = row.title
      p = Post.second
      p = Post.left_joins(:comments).size
      p = Post.unscoped.size
      p = post.comments.calculate(:sum, :rating)
      p = Post.count_by_sql(sql) + Post.left_outer_joins(:tags).size + Post.fifth! + Post.second_to_last
      p = post.comments.load_async + post.comments.async_pluck(:id) + Comment.async_find_by_sql(sql)
      p = Admin::Post.visible_to(user).recent.first + post.comments.calculate("AVERAGE", :rating)
      p = Post.where(draft: true).count + Post.published.order(:title).first
      p = Data::Export.recent.first + post.comments.calculate(:sum, :"\#{currency}_cents")
      p = Post.calculate(:sum, "\#{currency}_cents")
      p = (Post.published).count + (Post.published).recent.first + (Post).first + Post.√.first
    SLIM
    messages = linter.call("show.html.slim", source).map { |offense| "#{offense.lineno}: #{offense.message.split(" quer").first}" }
    assert_equal ["1: `Post.published.count`", "2: `Post.group`", "3: `async_count`", "4: `ids`", "5: `Post.find_by_sql`",
      "7: `Post.second`", "8: `Post.left_joins`", "9: `Post.unscoped`", "10: `calculate`",
      "11: `Post.count_by_sql`, `Post.left_outer_joins`, `Post.fifth!`, `Post.second_to_last`",
      "12: `load_async`, `async_pluck`, `Comment.async_find_by_sql`", "13: `Admin::Post.visible_to.recent.first`, `calculate`",
      "14: `Post.where`, `Post.published.order`", "15: `Data::Export.recent.first`, `calculate`", "16: `Post.calculate`",
      "17: `Post.published.count`, `Post.published.recent.first`, `Post.first`, `Post.√.first`"], messages

    clean = <<~SLIM
      p = items.second + post.tags.fifth + Post::STATES.second + Post::STATES.keys.first
      p = taxes.calculate(:vat, price) + calculator.calculate(total) + post.comments.calculate(:sum)
      p = JSON.parse(json).first + I18n.available_locales.count + Date.current.all_week.first
      p = ::Rails.application.config.x.first + Search.new(params).find(id) + Cache.instance.find(key)
      p = ActiveSupport::TimeZone.us_zones.first + Set[1, 2].first + Thread.current[:locales].first
      p = SecureRandom.hex(8).first(4) + Nokogiri::HTML(post.body).css("img").first + COUNTRIES.keys.first
      p = Report.call(params).first + Post.build.comments.count + Post.cache[:ids].first
      p = Current.user.name.first + Nokogiri::HTML::DocumentFragment.parse(html).css("img").first + Base64.encode64(x).first
      p = Plan.current.limit + Current.group + Cart.current.order.total + Post.published.includes
      p = Post.cache.fetch(:ids).first + Post.cache.dig(:a, :b).first + Post.cache.values_at(:a).first
      p = Post.model_name.human.first + Post.human_attribute_name(:title).first + Post.column_names.first + Post.name.first
      p = Mime::Type.lookup(ext).first + Rack::Utils.parse_query(q).keys.first + Post.columns.first
      p = Post.reflect_on_all_associations.first + Post.columns_hash.keys.first + Post.reflect_on_association(:a).name.first
      p = stats.calculate(:average, scores) + stats.async_average
      p = (Post.published.to_a - hidden).first + (Post.statuses.keys - ["draft"]).first + (!Post.closed).first
      p = (Post.current = user).first
    SLIM
    assert_empty linter.call("show.html.slim", clean)

    bom = "ruby:\n  ﻿# encoding: euc-jp\n  x = Café.publié.first\n"
    assert_equal ["`Café.publié.first` queries"], linter.call("show.html.slim", bom).filter_map { _1.message.split(" the").first if _1.rule == "DatabaseQueries" }

    invalid = "p = post.comments.calculate(\"\\xFF\", :rating) + Post.count\n"
    assert_equal ["`Post.count` queries"], linter.call("show.html.slim", invalid).map { _1.message.split(" the").first }
  end

  def test_conditionals_rubocop_would_rewrite
    source = <<~SLIM
      - if post.published?
        - if current_user.admin?
          = link_to "Edit", edit_post_path(post)
      - if !post.draft?
        p Published
      - else
        p Draft
      - unless post.draft?
        p Published
      - else
        p Draft
    SLIM
    assert_offenses ["SoleNestedConditional:2", "NegatedIfElseCondition:4", "UnlessElse:8"], source
  end

  def test_sole_nested_conditional_writes_the_merged_condition
    source = "- unless post.draft?\n  - if current_user.can?(:edit, post)\n    p a\n- if a || b\n  - unless c == d\n    p b\n" \
      "- if local_assigns.fetch :compact, false # c\n  - if post.draft?\n    p c\n- if a\n  - if b then x = 1 else x = 2 end\n"
    messages = SuperSlim::Linter.new.call("show.html.slim", source).map(&:message)

    assert_equal ["Merge this `if` into the one around it: `if !post.draft? && current_user.can?(:edit, post)`",
      "Merge this `unless` into the one around it: `if (a || b) && !(c == d)`",
      "Merge this `if` into the one around it: `if (local_assigns.fetch :compact, false) && post.draft?`"], messages
  end

  def test_conditions_with_a_comment_inside_or_spread_over_lines
    source = "- if # TODO: a real check\n  - if post.draft?\n    p a\n" \
      "- if post.published?\n  - if current_user.can?(\n      :edit, # the editors\n      post)\n    p b\n" \
      "- if post.published?\n  - if current_user.can?(\n      :edit,\n      post)\n    p c\n" \
      "- if !current_user.can?(\n    :edit, # the editors\n    post)\n  p d\n- else\n  p e\n" \
      "- if !current_user.can?(\n    :edit,\n    post)\n  p f\n- else\n  p g\n"
    offenses = SuperSlim::Linter.new.call("show.html.slim", source).reject { _1.rule == "SlimSyntax" }
    messages = offenses.map { "#{_1.lineno}: #{_1.message}" }

    assert_equal ["2: Merge this `if` into the one around it",
      "5: Merge this `if` into the one around it",
      "10: Merge this `if` into the one around it: `if post.published? && current_user.can?(:edit, post)`",
      "20: Write `if current_user.can?(:edit, post)` and swap the branches"], messages
  end

  def test_merged_conditions_read_as_ruby_reads_them
    source = "- if feature \"beta\"\n  - if post.draft?\n    p a\n- if x == ?#\n  - if e\n    p b\n" \
      "- if x  then\n  - if d\n    p c\n- if a.tr(?#,\n    \"\")\n  - if b\n    p d\n" \
      "- if !starts_with ?#\n  p e\n- else\n  p f\n- if !a.tr(?#,\n    \"\").empty?\n  p g\n- else\n  p h\n" \
      "- if !yield(:sidebar).nil?\n  p i\n- else\n  p j\n- if a; b\n  - if c\n    p k\n- if x.is_a?Foo\n  - if b\n    p l\n" \
      "- if (\n    a\n    b)\n  - if c\n    p m\n- if !x.is_a?Foo\n  - if b\n    p n\n- if defined?x\n  - if b\n    p o\n"
    offenses = SuperSlim::Linter.new.call("show.html.slim", source).reject { _1.rule == "SlimSyntax" }

    assert_equal ["2: Merge this `if` into the one around it: `if (feature \"beta\") && post.draft?`",
      "5: Merge this `if` into the one around it: `if (x == ?#) && e`",
      "8: Merge this `if` into the one around it: `if x && d`",
      "12: Merge this `if` into the one around it: `if (a.tr(?#, \"\")) && b`",
      "23: Write `if yield(:sidebar).nil?` and swap the branches",
      "28: Merge this `if` into the one around it",
      "31: Merge this `if` into the one around it: `if (x.is_a?Foo) && b`",
      "36: Merge this `if` into the one around it",
      "39: Merge this `if` into the one around it: `if (!x.is_a?Foo) && b`",
      "42: Merge this `if` into the one around it: `if (defined?x) && b`"], offenses.map { "#{_1.lineno}: #{_1.message}" }
  end

  def test_conditionals_with_another_branch_or_a_compound_condition_pass
    source = <<~SLIM
      - if a
        - if b
          p
      - else
        p
      - if a
        - if b
          p
        - else
          p
      - if !a == b
        p
      - else
        p
      - if !a
        p
      - elsif b
        p
      - if !x in Integer
        p
      - else
        p
      - if !path.match?(/(/) && y
        p
      - else
        p
    SLIM
    assert_offenses [], source
  end

  def test_case_sensitive_xml_and_svg_tags
    assert_offenses [], "pubDate = date\n", path: "feed.rss.slim"
    assert_offenses [], "svg aria-hidden=\"true\"\n  linearGradient\n"
  end

  def test_configuration
    linter = SuperSlim::Linter.new("LineLength" => {"max" => 10}, "ButtonType" => {"enabled" => true},
      "DeprecatedClasses" => {"classes" => {"text-muted" => "text-body-secondary"}})
    offenses = linter.call("x.slim", "button.text-muted Ok, long line\n")

    assert_equal %w[LineLength ButtonType DeprecatedClasses].sort, offenses.map(&:rule).sort
  end

  def test_deprecated_classes_by_prefix_and_attributes
    linter = SuperSlim::Linter.new("DeprecatedClasses" => {"classes" => {"ml-*" => "ms-*", "badge-*" => "text-bg-*", "close" => "btn-close"}},
      "DeprecatedAttributes" => {"attributes" => {"data-toggle" => "data-bs-toggle"}})
    source = "span.ml-2.ml.badge-info.close\nbutton{\n  type=\"button\"\n  data-toggle=\"modal\"\n} Open\n"

    assert_equal ["`ml-2` is deprecated: use `ms-2`", "`badge-info` is deprecated: use `text-bg-info`",
      "`close` is deprecated: use `btn-close`", "`data-toggle` is deprecated: use `data-bs-toggle`"],
      linter.call("show.html.slim", source).map(&:message)
  end

  def test_bootstrap5_preset_under_the_entries_of_the_configuration
    linter = SuperSlim::Linter.new("DeprecatedClasses" => {"preset" => "bootstrap5",
                                                           "classes" => {"media" => nil, "text-muted" => "text-secondary", "badge-promo-*" => "promo-*"}},
      "DeprecatedAttributes" => {"preset" => "bootstrap5", "attributes" => nil})
    source = "span.ml-2.media.text-muted.badge-pill.badge-info.badge-promo-red.text-md-right\nbutton{\n  type=\"button\"\n  data-toggle=\"modal\"\n} Open\n"

    assert_equal ["`ml-2` is deprecated: use `ms-2`", "`text-muted` is deprecated: use `text-secondary`",
      "`badge-pill` is deprecated: use `rounded-pill`", "`badge-info` is deprecated: use `text-bg-info`",
      "`badge-promo-red` is deprecated: use `promo-red`", "`text-md-right` is deprecated: use `text-md-end`",
      "`data-toggle` is deprecated: use `data-bs-toggle`"],
      linter.call("show.html.slim", source).map(&:message)
  end

  def test_unknown_preset
    error = assert_raises(SuperSlim::Error) { SuperSlim::Linter.new("DeprecatedClasses" => {"preset" => "bootstrap4"}) }

    assert_equal "DeprecatedClasses: unknown preset `bootstrap4`, use one of: bootstrap5", error.message
  end

  def test_unescaped_output
    linter = SuperSlim::Linter.new("UnescapedOutput" => {"enabled" => true})
    source = <<~'SLIM'
      == post.body
      p = raw(post.body)
      a href==url = title
      p = t(".intro").html_safe
      p Hello #{{name}}
      ruby:
        intro = post.intro.html_safe
      p = form.raw_value
      p = t(".intro_html")
    SLIM
    offenses = linter.call("show.html.slim", source)

    assert_equal ["UnescapedOutput:1", "UnescapedOutput:2", "UnescapedOutput:3", "UnescapedOutput:4", "UnescapedOutput:5",
      "UnescapedOutput:6"], offenses.map { "#{_1.rule}:#{_1.lineno}" }
    assert_equal "`raw` skips HTML escaping: output with `=`, or render HTML from a translation key ending in `_html`", offenses[1].message
  end

  def test_unescaped_output_in_quoted_attributes_inline_html_and_interpolations
    linter = SuperSlim::Linter.new("UnescapedOutput" => {"enabled" => true})
    source = <<~'SLIM'
      a href=="#{url}" Next
      a title="#{{title}}" Next
      <p>#{{post.body}}</p>
      p Read #{post.intro.html_safe}
      a href=="/posts" Posts
      p Read \#{{post.intro}}
      ruby:
        labels = "#{{draft: 1}.size} labels"
      javascript nonce==nonce:
        start()
    SLIM
    messages = linter.call("show.html.slim", source).select { _1.rule == "UnescapedOutput" }
      .map { |offense| "#{offense.lineno}: #{offense.message[/\A`[^`]+`/]}" }

    assert_equal ["1: `==`", "2: `\#{{}}`", "3: `\#{{}}`", "4: `html_safe`", "9: `==`"], messages
  end

  def test_slim_syntax
    linter = SuperSlim::Linter.new("SlimSyntax" => {"enabled" => true})
    source = <<~SLIM
      = link_to(
          post.title,
          post_path(post),
        )
      = render Card.new(post:) # rubocop:disable Some/Cop
      p = post.title # the title
      - if post.published? # only then
        p Published
      - count = posts.size # all of them
      - posts.each_with_index # numbered
        p = count
      - posts.each do |post| # one by one
        p = post.title
      - for post in posts # each post
        p = post.title
      - posts.each do |post| # no children
      - authorize! # nothing else to do
      - case post.state # nothing else to do
      - when :draft
        p Draft
      = link_to post.title,
        post_path(post)
      = "Post #1"
    SLIM
    offenses = linter.call("show.html.slim", source).select { _1.rule == "SlimSyntax" }

    assert_equal ["SlimSyntax:1", "SlimSyntax:5", "SlimSyntax:6", "SlimSyntax:10", "SlimSyntax:16", "SlimSyntax:17"], offenses.map { "#{_1.rule}:#{_1.lineno}" }
    assert_equal "Slim, and so Brakeman, cannot read a comment after code: move it to a line of its own", offenses[1].message
  end

  def test_embedded_engines
    linter = SuperSlim::Linter.new("EmbeddedEngines" => {"enabled" => true, "forbidden_engines" => %w[javascript css]})

    assert_equal ["EmbeddedEngines:2"], linter.call("show.html.slim", "p Hello\njavascript:\n  alert(1)\nruby:\n  x = 1\n")
      .map { "#{_1.rule}:#{_1.lineno}" }
  end

  def test_hardcoded_text
    linter = SuperSlim::Linter.new("HardcodedText" => {"enabled" => true})
    source = <<~'SLIM'
      h1 Welcome
      p
        | Read the
          full story
      p = t(".title")
      p #{count} &mdash; 12
      ' &nbsp;
      / Comment
      p #{{name}}
      p #{tags.map { |tag| tag.name }.join} #{count}
      description
        | <![CDATA[
        = post.body
        | ]]>
    SLIM
    offenses = linter.call("show.html.slim", source)

    assert_equal ["HardcodedText:1", "HardcodedText:3"], offenses.map { "#{_1.rule}:#{_1.lineno}" }
    assert_equal "Translate `Read the full story` instead of writing it in the template", offenses.last.message
  end

  def test_include_and_exclude_globs
    linter = SuperSlim::Linter.new({"InlineStyles" => {"enabled" => true, "include" => ["app/**/*.slim"], "exclude" => ["app/views/*_mailer/**/*"]}},
      "/project")
    source = "p style=\"color: red\" Hello\n"

    assert_equal ["InlineStyles"], linter.call("/project/app/views/posts/show.html.slim", source).map(&:rule)
    assert_empty linter.call("/project/app/views/user_mailer/welcome.html.slim", source)
    assert_empty linter.call("/project/lib/templates/show.html.slim", source)
  end

  def test_offenses_of_one_line_come_in_rule_order
    offenses = SuperSlim::Linter.new.call("show.html.slim", "img src=\"/#{"a" * 120}.png\"\n")
    assert_equal %w[LineLength ImageAlt], offenses.map(&:rule)
    assert_equal %w[Indentation Tab TrailingWhitespace], SuperSlim::Linter::Rules.all.first(3).map(&:rule_name)
  end

  def test_aria_true_and_false_render_no_value
    offenses = SuperSlim::Linter.new.call("show.html.slim", ".toast aria-atomic=true aria-hidden=false aria-live=\"polite\" aria-busy=busy\n")

    assert_equal ["Write `aria-atomic=\"true\"`: Slim renders `aria-atomic=true` without a value",
      "Write `aria-hidden=\"false\"`: Slim renders `aria-hidden=false` as no attribute at all"], offenses.map(&:message)
  end

  def test_disable_directive_silences_its_rules_on_the_next_line_and_reports_unknown_ones
    source = "﻿/ super-slim:disable ImageAlt, IframeTitle, Typo\n\nimg src=\"/a.webp\"\nimg src=\"/b.webp\"\n"
    offenses = SuperSlim::Linter.new.call("show.html.slim", source)
    assert_equal [[1, "Directive", "`Typo` is not a rule of super-slim lint"], [1, "Directive", "Nothing to silence for `IframeTitle`"],
      [4, "ImageAlt", "Describe the image with `alt`, or mark it decorative with `alt=\"\"`"]], offenses.map { [_1.lineno, _1.rule, _1.message] }
  end

  def test_disable_directive_whose_rule_finds_nothing_is_reported
    offenses = SuperSlim::Linter.new.call("show.html.slim", "/ super-slim:disable ImageAlt, IframeTitle, LineLength\nimg src=\"/a.webp\"\n")
    assert_equal [[1, "Directive", "Nothing to silence for `IframeTitle`, `LineLength`"]], offenses.map { [_1.lineno, _1.rule, _1.message] }

    assert_offenses [], "/ super-slim:disable ImageAlt\n/ super-slim:disable ImageAlt\nimg src=\"/a.webp\"\n"
    assert_offenses [], "/ super-slim:disable LineLength\ndiv(\n  data-x=\"#{"x" * 130}\")\n"
  end

  def test_disable_directive_for_a_rule_that_is_off_here_is_not_reported
    source = "/ super-slim:disable InlineStyles, ImageAlt\np Hello\n"
    assert_equal [], SuperSlim::Linter.new({"ImageAlt" => {"enabled" => false}}).call("show.html.slim", source)
    assert_equal [], SuperSlim::Linter.new({"ImageAlt" => {"exclude" => ["admin/**/*"]}}).call("admin/show.html.slim", source)
    assert_equal [], SuperSlim::Linter.new({"ImageAlt" => {"include" => ["shop/**/*"]}}).call("admin/show.html.slim", source)
  end

  def test_disable_directive_takes_a_reason_after_two_dashes
    assert_offenses [], "/ super-slim:disable ImageAlt -- decorative, the caption says it all\nimg src=\"/a.webp\"\n"
    assert_offenses [], "/ super-slim:disable ImageAlt, -- decorative\nimg src=\"/a.webp\"\n"
    assert_offenses [], "/ super-slim:disable ImageAlt,-- decorative\nimg src=\"/a.webp\"\n"
    assert_offenses ["Directive:1", "ImageAlt:2"], "/ super-slim:disable ImageAlt--decorative\nimg src=\"/a.webp\"\n"
    assert_offenses [], "div\n  div\n    / super-slim:disable ImageAlt -- #{"decorative " * 12}reason\n    img src=\"/a.webp\"\n"
  end

  def test_disable_directive_silences_the_comments_after_it_but_not_its_own_text
    assert_offenses [], "/ super-slim:disable UnusedLocals\n/# locals: (title:)\np Hi\n", path: "_card.html.slim"
    linter = SuperSlim::Linter.new("StrictLocals" => {"enabled" => true})
    assert_equal [[3, "StrictLocals"]], linter.call("_card.html.slim", "/ Card\n\np Hi\n").map { [_1.lineno, _1.rule] }
    assert_equal [], linter.call("_card.html.slim", "/ Card\n/ super-slim:disable StrictLocals -- rendered by a gem\np Hi\n")
    assert_offenses ["Directive:1", "TrailingWhitespace:1"], "/ super-slim:disable TrailingWhitespace \np Ho\n"
    assert_offenses ["Directive:2", "TrailingWhitespace:3"], "p\n/ super-slim:disable TrailingWhitespace\n  note \np Ho\n"
  end

  def test_disable_directive_followed_by_comments_only_reaches_the_end
    assert_offenses [], "p Hi\np Ho\n/ super-slim:disable TrailingBlankLines\n/ end of card\n\n\n"
    assert_offenses [], "/ super-slim:disable UnusedLocals\n/# locals: (title:)\n", path: "_card.html.slim"
  end

  def test_disable_directive_naming_no_rule_is_reported
    ["/ super-slim:disable -- decorative", "/ super-slim:disable", "/ super-slim:disable ,"].each do |directive|
      offenses = SuperSlim::Linter.new.call("show.html.slim", "#{directive}\nimg src=\"/a.webp\"\n")
      assert_equal [[1, "Directive", "Names no rule to silence"], [2, "ImageAlt", nil]],
        offenses.map { [_1.lineno, _1.rule, (_1.message if _1.rule == "Directive")] }
    end
  end

  def test_disable_directive_separates_rule_names_with_any_space_and_reaches_trailing_blank_lines
    assert_offenses [], "/ super-slim:disable ImageAlt,\u00a0LineLength\nimg src=\"/a.webp\" title=\"#{"a" * 120}\"\n"
    assert_offenses [], "/ super-slim:disable ImageAlt\u00a0--\u00a0decorative\nimg src=\"/a.webp\"\n"
    assert_offenses [], "p Hi\n/ super-slim:disable TrailingBlankLines\np Ho\n\n\n"
  end

  def test_disable_directive_covers_the_lines_its_line_goes_on_over
    source = "/ super-slim:disable ,LineLength\ndiv(\n  data-x=\"#{"x" * 130}\")\np\n  | #{"y" * 130}\n"
    assert_offenses ["LineLength:5"], source
  end

  def test_disable_directive_skips_comments
    assert_offenses [], "/ super-slim:disable ImageAlt\n/ Hero\nimg src=\"/a.webp\"\n"
    assert_offenses [], "/ super-slim:disable ImageAlt\n/ super-slim:disable ButtonType\nimg src=\"/a.webp\"\nbutton Save\n"
  end

  def test_disable_directive_with_no_line_after_it_is_reported
    assert_offenses ["Directive:2"], "p\n/ super-slim:disable ImageAlt\n"
  end

  def test_disable_directive_skips_html_comments_and_the_reason_nested_below_it
    assert_offenses [], "/ super-slim:disable ImageAlt\n/! note\nimg src=\"/a.webp\"\n"
    assert_offenses [], "/ super-slim:disable ImageAlt -- the reason\n  goes on #{("here " * 30).strip}\nimg src=\"/a.webp\"\n"
  end

  def test_disable_directive_at_the_end_of_a_block_silences_nothing_outside_it
    assert_offenses ["Directive:3", "ImageAlt:4"], "div\n  p a\n  / super-slim:disable ImageAlt\nimg src=\"/a.webp\"\n"
    assert_offenses ["Directive:3", "ImageAlt:5"], "div\n  p a\n  / super-slim:disable ImageAlt\n  / note\nimg src=\"/a.webp\"\n"
    assert_offenses [], "div\n  p a\n  / super-slim:disable LineLength\n  / #{"x" * 130}\np b\n"
  end

  def test_disable_directive_followed_by_comments_only_is_reported_for_a_rule_that_is_off
    assert_offenses ["Directive:2"], "p Hi\n/ super-slim:disable ButtonType\n/ end\n"
  end

  def test_line_length_counts_a_line_that_only_looks_like_a_directive
    assert_offenses ["Directive:1", "Directive:1", "LineLength:1"], "/ super-slim:disable Nope #{"x" * 130}\np Hi\n"
    assert_offenses ["Directive:1", "LineLength:1"], "/ super-slim:disable #{"x" * 130}\np Hi\n"
  end

  def test_trailing_blank_lines_with_crlf_line_endings
    assert_offenses ["TrailingBlankLines:3"], "p Hi\r\n\r\n\r\n"
    assert_offenses [], "p Hi\r\n"
  end

  def test_strict_locals_leaves_a_partial_of_comments_only_alone
    linter = SuperSlim::Linter.new("StrictLocals" => {"enabled" => true})
    assert_empty linter.call("_card.html.slim", "/ Nothing here yet\n")
  end

  def test_a_source_in_another_encoding_is_read_as_utf8
    ["div.a Hé\n".b.freeze, "div.a Hé\n".dup.force_encoding("ISO-8859-1").freeze].each do |source|
      assert_equal [[1, "RedundantDiv"]], SuperSlim::Linter.new.call("show.html.slim", source).map { [_1.lineno, _1.rule] }
    end
  end

  def test_layout_rules_stay_quiet_where_format_is_off
    assert_offenses ["Indentation:6"], "div\n  / super-slim:format off\n  p\n       span    a\nspan\n   em\n"
  end

  def test_syntax_errors_are_offenses
    assert_offenses ["Syntax:2"], "p\n  a(href='/'\n"
  end

  private

  def assert_offenses(expected, source, path: "app/views/show.html.slim")
    offenses = SuperSlim::Linter.new.call(path, source)
    assert_equal expected.sort, offenses.map { |offense| "#{offense.rule}:#{offense.lineno}" }.sort
  end
end
