# Changelog

## [Unreleased]

## [3.14.2] — 2026-12-26

`rubocop --autocorrect-all` no longer breaks templates: it broke 32 of 6,097 public ones, now none.

**Fixed**
- 28 more RuboCop cops are off in `.slim` files, because their corrections could split a line, move code out of its `ruby:` block or drop what continues a line. 14 of them are on by default in RuboCop, such as `Style/CommentedKeyword`, `Style/SymbolArray`, `Style/WordArray` and `Layout/SpaceInsideArrayLiteralBrackets`. They no longer report anything in templates, and still run on Ruby files.
- `= link_to("a", b) + " c"` is no longer corrected to an interpolated string, whose link Rails escaped: visitors saw its tags as text.
- `h1 ="a"` is no longer corrected to `h1 ='a'`, which Slim reads differently. RuboCop skips a string glued to the `=`, and still checks `h1 = "a"`.

## [3.14.1] — 2026-12-26

`rubocop --autocorrect-all` no longer breaks a `ruby:` block by moving part of its code out of it.

**Fixed**
- When Ruby starts on the line of `ruby:` and goes on below, such as a heredoc or a `begin … rescue`, RuboCop skips the block again. Since 3.14.0, autocorrection could move the end of the heredoc or the `rescue` to column 0, which broke the template. Put the code below `ruby:` to have it checked.
- A comment at the end of a `ruby:` block stays in the block: `Layout/CommentIndentation`, which moved it to column 0, no longer runs on templates.

## [3.14.0] — 2026-12-26

`super-slim lint` runs in 11 to 18% less time, and RuboCop checks Ruby written on the line of `ruby:`.

**New**
- `SUPER_SLIM_JOBS=4` caps `super-slim lint` and `super-slim format` at four processes, for a CI runner short on memory; `1` runs them in the current process. Without it, both still use up to one process per core.

**Faster**
- `super-slim lint`: the 6,097 templates of 30 open-source projects take 430 ms instead of 527 without JIT, and 593 ms instead of 670 with YJIT. This makes up for most of the time lint had gained in 3.10.0.
- RuboCop on templates with accents, emoji or other characters past ASCII: extracting their Ruby takes about 40% less time.
- Compiling a template allocates 12% fewer objects, for the same compile time.

**Fixed**
- RuboCop checks and corrects Ruby written on the same line as `ruby:`, such as `ruby: total = sum( 1 )`, which it skipped without a word. Templates that use this form may get new offenses.
- When an attribute of an embedded engine, such as `ruby` or `javascript`, goes on over several lines, `rubocop --autocorrect-all` no longer rewrites its text as if it were Ruby, `super-slim format` no longer refuses some valid templates, and RuboCop no longer misses the offenses after it when it holds a character such as `é`. RuboCop skips a `ruby:` block whose code starts on the line where such an attribute ends.

## [3.13.0] — 2026-12-25

Tags with attribute splats render in 15 to 35% less time, and empty dynamic tags close properly in Rails.

**Breaking**
- In a `*splat`, only `true` itself renders an attribute without a value, and only `false` and `nil` drop one. An object that wraps them renders as text: `*{hidden: SimpleDelegator.new(true)}` gives `hidden="true"`, where Slim gives `hidden`. In `data` and `aria` hashes, this applies to a wrapped `true`. Attributes written on the tag (`hidden=flag`) already worked this way.

**Faster**
- Tags with a `*splat`: 24 links render in 22% less CPU time without JIT and 35% less with YJIT, a form of 12 fields in 15% and 23% less. Tags with a `data=` or `aria=` hash gain too.
- `.card class=("featured" if post[:featured])` compiles to a plain condition: a list of 24 cards renders in 10% less CPU time without JIT and 5% less with YJIT, with 12 fewer allocations.

**Fixed**
- In Rails, a dynamic tag whose content renders nothing, such as `*{tag: "ul"}` around an empty loop, renders `<ul></ul>` instead of `<ul />`, which browsers leave open around the elements that follow.
- An object whose `nil?` is true but that isn't `nil` renders in a `*splat`, as in Slim, instead of disappearing.
- `a data=={id: nil} data-id="7"` renders the later value, as in Slim, instead of raising "Multiple data-id attributes specified".

## [3.12.1] — 2026-12-11

The linter runs from any Ractor on Ruby 3.3.

**Fixed**
- On Ruby 3.3, linting from a Ractor other than the main one no longer fails unless `super_slim/formatter` was required first: `require "super_slim/linter"` now loads all it needs.

## [3.12.0] — 2026-12-10

DatabaseQueries follows scope chains and stops flagging records already loaded, and the formatter leaves generator templates and short calls alone.

**New**
- DatabaseQueries, off by default, follows a chain back to its model through the scopes in between (`Post.published.count`, `Category.sorted.roots.includes(:children)`), so a template it passed may now be reported. It also knows `ids`, `find_by_sql`, `count_by_sql`, `load_async` and the `async_` methods on any receiver; `calculate` with a Rails operation and a column; and `group`, `unscoped`, `left_joins`, `left_outer_joins`, `second` to `fifth`, `forty_two`, `second_to_last` and `third_to_last` on a model.

**Fixed**
- DatabaseQueries no longer reports `pluck`, `pick` or `ids` on records the controller loaded (`@posts.pluck(:id)`, `post.comments.pluck(:body)`), which Rails answers without a query. It still reports them on a relation that queries again: after a model, a scope, `find` or `find_by_*`, or an Active Storage or Action Text scope.
- `super-slim format` leaves Rails generator templates that mix ERB into Slim (`lib/templates/slim/scaffold/_form.html.slim`) unchanged, instead of moving their `= f.input` line out of its wrapper or refusing them. A view with lines that open with `<%`, such as EJS templates inside a `script`, is left whole too.
- With `max_line_length`, `format` no longer cuts a line after `.sub(\` or `helper_path(\` when only a backslash would cut it: the line stays whole. Lines already cut that way keep their layout until you join them by hand.
- Under Prism 0.19 (Ruby 3.3 without RuboCop), a byte order mark before a `coding:` comment in a `ruby:` block no longer changes how the linter reads the block.

## [3.11.0] — 2026-12-01

DatabaseQueries catches the reads it missed, and the linter reads every template as UTF-8.

**New**
- DatabaseQueries, off by default, reports more reads, so a template it passed may now be reported: `find_sole_by` and `average(:column)` on any receiver; `preload`, `eager_load`, `distinct`, `first!`, `last!` and `take!` on a model; `take` and `sole` on a model, unless the constant holds a value (`Post::IDS.take(3)` passes).

**Fixed**
- DatabaseQueries names a constant written across lines as code reads it (`Post::Comment.count`, without the line break and comment after `::`), keeps `self::`, and names a call under a namespace read from code (`record.class::Comment.where`) by its method alone.
- A `coding:` comment on the first line of a `ruby:` block no longer changes how the linter reads the block: Slim compiles it into the template, which is UTF-8. A name like `Café` was split in two before DatabaseQueries read it, and InstanceVariables crashed on `@café`.

## [3.10.1] — 2026-11-30

DatabaseQueries tells a constant holding a value from a model.

**Fixed**
- DatabaseQueries no longer reports `first`, `count`, `find` with a block and the like on a constant in capitals that sits in a namespace or has an underscore (`Post::STATES.first`, `MAX_SIZES.last`): it holds a value, not a model. `all`, `order`, `where`, `find(id)` and `sum(:column)` are still reported on it, and a bare capital name (`FAQ.all`) still names a model. A `/ super-slim:disable DatabaseQueries` written for such a constant now silences nothing and is reported: remove it.

## [3.10.0] — 2026-11-30

The linter catches Ruby written into JavaScript, invalid HTML, accessibility gaps and Turbo mistakes, and finds `.super-slim.yml` from any subdirectory.

**Breaking**
- Nine new rules are on by default, so `super-slim lint` may report templates it passed before: UnsafeJavaScriptAttribute, DuplicateAttribute, NestedForms, BlockInParagraph, DetailsSummary, AriaHiddenFocusable, SvgAccessibleName, EmptyHeading and TurboPermanentId. `enabled: false` in `.super-slim.yml` turns one off.
- `lint` and `format` read the nearest `.super-slim.yml` from the current directory up to the root of the repository, not only the current directory's: a configuration in a parent directory now applies, and its `include:` and `exclude:` match paths from its own directory.
- A directory `lint` or `format` cannot read is reported and fails the run, instead of being skipped without a word.

**New**
- `--config PATH` (or `-c PATH`) names the configuration file for `lint` and `format`, and `--` ends the options.
- UnsafeJavaScriptAttribute: Ruby in an `on*` attribute or a `javascript:` URL that doesn't go through `to_json`, which HTML escaping doesn't protect there.
- UnsafeScriptInterpolation and ScriptNonce, off by default: `#{}` in `javascript:` blocks and `script` tags, and scripts without the Content Security Policy nonce.
- DuplicateAttribute, NestedForms (`button_to` included), BlockInParagraph and DetailsSummary: HTML that fails to compile, or that browsers build otherwise than written.
- AriaHiddenFocusable, SvgAccessibleName and EmptyHeading, plus Autofocus and GenericLinkText, off by default.
- TurboPermanentId, plus RailsUjsAttributes, off by default, for apps moving from Rails UJS to Turbo.

**Fixed**
- A file name that is not valid UTF-8, or a run under the C locale, no longer crashes `lint` and `format`.
- `.super-slim.yml`: keys YAML reads as `~` or `false`, entries under `classes:` and `attributes:` that are not names, and unknown presets, now for `format` too, are reported; a missing file, a FIFO, a broken symlink or UTF-16 gets a plain message; `version` no longer reads it; the RuboCop plugin falls back to the defaults when it is broken.
- Errors reach stderr under `RUBYOPT=-W0`, and C1 controls, bidirectional overrides and backslashes are escaped in what `lint` prints.
- `include:` and `exclude:` follow a path that reaches the project through a symlink, and GitHub annotations name a templates directory symlinked out of the workspace.
- `--stdin`: `-h` prints the usage on stderr and gives the template back, a terminal is refused before anything is read, stdin is drained after an early error, and each wrong use gets its own message.
- Disable comments skip `/!` comments and a reason continued on the lines below, no longer reach a line outside their block, and are reported when only comments follow for a rule that is off. LineLength exempts only comments that name real rules.
- TrailingBlankLines reads CRLF endings, StrictLocals leaves a partial of comments only alone, and a source read as bytes or in another encoding no longer crashes RedundantDiv.

## [3.9.0] — 2026-11-30

The linter writes JSON and GitHub annotations, reads a template from stdin for editors, and reports disable comments that no longer silence anything.

**Breaking**
- In GitHub Actions, `super-slim lint` follows its lines with one `::error` annotation per offense, shown on the pull request. `--format text` prints the lines alone, as before.
- `super-slim lint` reports a `/ super-slim:disable` comment that silences nothing: no rule named, an unknown rule, no line after it, or a rule that finds nothing on the lines it covers. A comment left behind once its template was fixed fails `lint` until it goes. A rule turned off, or kept away by `include:` and `exclude:`, is not reported.
- StrictLocals reports the partial's first line of code instead of line 1, so that a disable comment above it reaches it.

**New**
- `super-slim lint --format json` prints the offenses as one array: path, line, column, rule, message and link to the rule. `--format github` prints only the annotations.
- `super-slim lint --stdin PATH` and `super-slim format --stdin PATH` read the template from stdin, for an editor's unsaved buffer. PATH names it in messages and for `include:` and `exclude:`. `format` writes the template formatted to stdout, or unchanged whenever it stops short.
- A disable comment takes a reason after ` -- `, and covers the comments after it: UnusedLocals on `/# locals:` can be silenced.

**Faster**
- Linting a template full of disable comments: 16,000 lines with one every other line take 0.08 s instead of 5 s.

**Fixed**
- Template text, file names and `.super-slim.yml` errors can no longer slip a GitHub workflow command (`::stop-commands::`, `##[`) into a CI log.
- An unreadable `.super-slim.yml` (a directory, no permission) is a one-line usage error, exit 64, instead of a backtrace.

## [3.8.2] — 2026-11-28

A `#` in a regexp or a character literal no longer breaks templates Slim renders, `super-slim format` takes negated conditions it used to refuse, and five lint rules give advice that holds.

**Fixed**
- A `#` inside a regexp, a %-literal or a character literal (`= name.split /#/`, `- when /#\d/`, `%w|a #b|`, `= name + ?#`, `= s.end_with? ?#`) no longer cuts the line of code: templates Slim renders no longer raise a SyntaxError.
- `super-slim format` no longer refuses a template whose negated `- if !…` continues onto the next line, or holds a range, `in`, a subtraction or `; else`. An operator inside a string or brackets no longer stops it from becoming `- unless`.
- SlimSyntax no longer reports comments on `-` lines that Slim reads (`- if post.published? # c`, `- count = 1 # c`), only those that hide the `do` or the `end` Slim adds.
- UnnecessaryStringOutput and UnnecessaryInterpolation suggest text that renders the same: they keep the spaces from `=<`, `=>`, `'`, `|<` and `|>`, and put text Slim would read inline as an attribute or a tag (`x=1`, `: x`) on its own line under the tag.
- SoleNestedConditional writes out the merged condition (`if !a && b`) instead of "merge with `&&`", which was wrong under an outer `unless` or around `||`. It suggests no condition when it can't write one that Ruby reads the same way.
- NegatedIfElseCondition no longer suggests `if x in Integer` for `- if !x in Integer`, and now reports `- if !(a > b)` and conditions spread over lines.

## [3.8.0] — 2026-11-26

SuperSlim now works from any Ractor, and the formatter and the linter load on their own.

**New**
- Compiling, rendering, formatting and linting work from any Ractor, with the same result as on the main one.
  Outside the main Ractor, escaping needs erb 5.0.2 and parsing Prism 1.5, which Ruby 4.0 ships: Ruby 3.3 and 3.4
  need `gem "erb"` in the Gemfile, and `gem "prism"` when theirs is older. Ruby 3.3, which can't autoload outside
  the main Ractor, needs `require "super_slim/formatter"` on the main Ractor first. A `markdown:` block still
  compiles on the main Ractor only. The constants under `SuperSlim` are now deeply frozen, nested values included.

**Fixed**
- `require "super_slim/formatter"` and `require "super_slim/linter"` work without `require "super_slim"` first: the
  formatter raised `NameError` while loading, and the linter on its first call. Requiring the formatter after the
  engine no longer warns of a circular require under `ruby -w`.

## [3.7.0] — 2026-11-24

Faster rendering of splats and data hashes, faster compiling, and one fix.

**Faster**
- Tags with a splat (`*attrs`) or a `data=`/`aria=` hash allocate a third fewer objects per render: a form of twelve
  fields went from 258 to 138 allocations per render, 4% faster without JIT and 9% with YJIT. Rails compiles
  templates without `frozen_string_literal`, so each attribute name passed to the runtime allocated a string.
- Compiling allocates 30% fewer objects and takes 5% less time on 6,097 public templates, with and without YJIT.
  The compiled Ruby is unchanged.

**Fixed**
- `SuperSlim.compile(source, html_safe: nil)` no longer compiles a dynamic class or a splat into code that raises
  `ArgumentError` when it renders: `nil` works like `false`.

## [3.6.3] — 2026-11-21

One fix: a line break inside an interpolation of a quoted attribute no longer shifts the lines that follow.

**Fixed**
- A quoted attribute whose `#{…}` spans lines, such as `p title="#{t(:title,` then `count: 2)}"` on the next line,
  no longer moves every later line one line down per break in backtraces, `__LINE__` and compile errors. The
  attributes of a `ruby:` or `markdown:` block keep their lines too.

## [3.6.2] — 2026-11-20

Template errors found while compiling now point at their template line, in Rails too.

**Fixed**
- `Explicit end statements are forbidden`, `Multiple … attributes specified`, `Invalid xml directive in html mode`
  and `Invalid doctype` are raised as `SuperSlim::SyntaxError` with the file, the line and a caret, like parse
  errors, so Rails' error page shows the template line instead of `compiler.rb`. They are still a `SuperSlim::Error`.
- Code on the `ruby:` line itself, or an empty `ruby:` block, no longer moves every later line two lines down in
  backtraces and `__LINE__`.
- Without `file:`, parse errors and `Invalid UTF-8` start their backtrace at `(__TEMPLATE__):<line>`, like the
  others.

## [3.6.1] — 2026-11-11

One fix: `InstanceVariables` no longer reports an `@` that no name follows.

**Fixed**
- `InstanceVariables` no longer reports ``Pass `@` to the partial as a local`` on an `@` that no name follows, as in
  the `_form.html.slim` scaffold template simple_form installs, `= simple_form_for(@<%= singular_table_name %>)`. 3.6.0
  did, 3.5.0 did not.

## [3.6.0] — 2026-11-11

The linter reads all the Ruby of a template and `.super-slim.yml` is checked when it is read: `super-slim lint` may
report lines it passed before, and a configuration with a misspelt name or a wrong value now stops with an error.

**New**
- A rule, an option or a setting that `.super-slim.yml` misspells stops `lint` and `format` with a usage error that
  names it and lists the known ones, instead of being ignored: `LineLenght:` left the limit at 120, and a rule carried
  over from slim-lint, such as `RuboCop:`, did nothing. Rename or remove the entry.
- A wrong value in `.super-slim.yml` is reported with the setting it belongs to. `max: "120"`, `classes: [close]`,
  `enabled: "false"`, `tailwind_classes: maybe`, `max_line_length: 0` and `attribute_delimiters: "<>"` failed on
  every template, ended in a backtrace or were taken at their word.

**Fixed**
- `InstanceVariables` reads interpolated text, quoted attributes, inline HTML and `ruby:` blocks, not only `-` and `=`
  lines and code attributes, and reports each variable on its own line when code spreads over several. An `@` in a
  string, as in `"npm/@scope/package"`, is no longer taken for one.
- `UnusedLocals` no longer reports a local read in inline HTML, in an interpolation holding braces such as
  `#{tags.map { |tag| tag.name }}`, in an attribute of `javascript:` or `css:`, or through
  `binding.local_variable_get`.
- `UnescapedOutput` reports `href=="#{url}"`, `#{{}}` in a quoted attribute or in inline HTML, and `html_safe` or
  `raw` inside an interpolation. `DatabaseQueries` and `UnnecessaryInterpolation` read interpolations holding braces,
  and `HardcodedText` no longer takes their code for text.
- An offense inside an HTML comment (`/!`) at the top of a template is reported on its line, not without one.
- With `max_line_length`, `super-slim format` writes a template that `format --check` accepts. A second run could
  rewrite a hash the first had spread, a call with two spaces before its first argument, the children of an output
  moved onto its tag, or a `-` line joined beside a `ruby:` block. A template the wrapper changes takes about 30%
  longer to format; one already formatted takes the same time.
- With `max_line_length`, a `- rescue` or `- ensure` line longer than the limit no longer makes `super-slim format`
  refuse the template with a `NoMethodError`.
- Outside Rails, a dynamic tag with content, `*{tag: "section"} Hello`, no longer compiles to Ruby that warns under
  `ruby -w`.

## [3.5.0] — 2026-11-08

Six lint rules and a page that documents every rule. Four of the new rules are on by default, so `super-slim lint` may
report lines it passed before.

**New**
- The website gives each lint rule its own entry: why it exists, a flagged and a clean example, its settings with
  their defaults, and whether `super-slim format` fixes it. `super-slim lint` prints the link to each rule it reports,
  on stderr.
- `AnchorHref` also flags `href="#"` and `javascript:` URLs, links that stand in for a button.
- `UnusedLocals`, on by default, flags a local declared in `/# locals:` that the partial never reads. The shorthand
  `render "card", post:` counts as a read; a template that reads `local_assigns` is left alone.
- `SoleNestedConditional`, `NegatedIfElseCondition` and `UnlessElse`, on by default, flag an `if` alone inside
  another, `- if !x` with an `else`, and `- unless` with an `else`: RuboCop's cops for these can't see `-` lines.
- `InlineEventHandlers`, off by default, flags `onclick`, `onchange` and the other `on*` attributes, which a strict
  Content Security Policy blocks.
- `DatabaseQueries`, off by default, flags `where`, `find_by`, `pluck`, `exists?` and the like, and `Model.all`,
  `Model.order` and the like, written in a template.

## [3.4.1] — 2026-11-07

One fix: `super-slim format` no longer writes `-` lines that `super-slim lint` flags.

**Fixed**
- `super-slim format` no longer turns a one- or two-line `ruby:` block into `-` lines that make three in a row with
  the ones around it, which ConsecutiveControlStatements then flagged and a format-then-lint commit hook refused.
  `#{}` in a string no longer keeps a line out of a `ruby:` block.

## [3.4.0] — 2026-11-07

One layout for inline tags, short children, `ruby:` blocks and negated conditions.

**New**
- `super-slim format` puts tags nested inline after a colon (`tr: td = total`) one per line, their children going as
  many levels deeper. A line whose text goes on below keeps its inline tags.
- `-` lines and `ruby:` blocks next to each other at one depth make one run of code: three lines or more go in a
  `ruby:` block, as the ConsecutiveControlStatements rule asks, and fewer on `-` lines. Only lines of Ruby complete on
  their own move.
- With `max_line_length`, a tag whose only child is one `=` output or one line of `|` text takes it on its own line
  when both fit: `td = total`, `p Hello`. Text that could read as an attribute stays below.
- `- if !condition` becomes `- unless condition` when the `!` covers the whole condition and no `else` follows. The
  formatter's check takes the two for the same code.
- Lines under `/ super-slim:format off` stay out of these rules.

## [3.3.0] — 2026-11-07

Formatted templates that Slim and Brakeman read, lines and rules you can opt out of, and a formatter about 30% faster.

**New**
- `/ super-slim:format off` keeps the lines after it as written, up to `/ super-slim:format on` or the end of their
  block, and `/ super-slim:disable Rule, OtherRule` silences rules for the next tag or line of code. An unknown rule
  name, or a directive with no line after it, is reported.
- The `SlimSyntax` lint rule, on by default, flags what Slim, and so Brakeman, can't read: code continued after an
  opening bracket, and a comment after code.
- The `AriaBooleanValue` lint rule, on by default, flags `aria-*=true`, which renders without a value, and
  `aria-*=false`, which Slim leaves out.
- `super-slim format` removes a blank line at the start of a block, sets a partial's first-line `/# locals:`
  signature apart with a blank line, and writes the `do` that Slim adds to a line of code whose children render
  something.

**Faster**
- `super-slim format` is about 30% faster: it compares the compiled Ruby as text before parsing it, and reads each
  template once.

**Fixed**
- With `max_line_length`, `super-slim format` spreads a long call one argument per line, each line but the last
  ending with a comma, instead of between brackets that close on a line of their own. Slim only continues code after
  a comma or a backslash, so since 3.2.0 Brakeman could check nothing in a wrapped template. Formatting again
  repairs the templates already written, a tag's output after its attributes included. A first argument too long to
  follow its call, or the brackets or the `do` that close the last one, go to the next line after a backslash.
- Code spread by hand with a comment inside stays as written, instead of keeping the formatter from wrapping
  anything else in its file.

## [3.2.2] — 2026-11-06

`super-slim format` no longer joins code spread by hand into lines past `max_line_length`.

**Fixed**
- With `max_line_length`, an argument that still passes the limit once its call is spread one argument per line
  spreads its own elements or arguments in turn, an array before `.join` included, instead of coming back on one
  long line. Code spread by hand, such as a string continued with a backslash, keeps its layout whenever the
  formatted one would hold a longer line.

## [3.2.1] — 2026-11-06

A comment after Ruby code no longer breaks the template.

**Fixed**
- A comment that ends a line of Ruby code, as in
  `= render CardComponent.new(post:) # rubocop:disable Some/Cop -- reason`,
  no longer makes the template a syntax error: it is left out of the
  compiled Ruby, after `=`, `==` and `-` alike, so a RuboCop directive can
  sit on the line it is about. Slim refuses these lines.

## [3.2.0] — 2026-11-06

One layout per line and per tag in `super-slim format`, cache digests that follow Slim partials, and a faster lint.

**New**
- With `max_line_length`, `super-slim format` gives each line one layout: Ruby code spread over several lines is
  joined back when it fits, and a longer call spreads its arguments one per line between parentheses, each followed
  by a comma. Code spread by hand stays as it is when this layout would pass the limit.
- A tag's attributes stand without delimiters when they fit on its line, and one per line inside
  `attribute_delimiters` when they don't. A literal `id` or `class` becomes a shortcut, a repeated class shortcut
  goes, and attributes follow one order, from `id` and `class` to `aria-*` and `role`. The formatter takes attribute
  values to have no side effects.

**Faster**
- `super-slim lint` is 11 to 22% faster, and finding templates from an app's root skips `node_modules` and `tmp`:
  twice as fast.

**Fixed**
- The digest of a `cache` block in a Slim view now follows the partials it renders, as in ERB: a changed partial
  no longer serves a stale fragment. A partial whose name is computed needs `/# Template Dependency: path`. Each
  such fragment is rebuilt once after the upgrade, and Rails 8.0 processes without eager loading now load Prism
  with Action View.
- The RuboCop plugin's autocorrect works on templates with CRLF line endings, and `super-slim format` keeps the
  spaces a line renders.

## [3.1.1] — 2026-11-06

Two ways for data to inject markup closed, hostile templates read in linear time, and Prism kept out of rendering.

**Fixed**
- Loading SuperSlim no longer loads Prism, which only `super-slim format` needs: since 3.1.0, every process that
  loaded the gem, each Puma worker included, paid Prism's load time and about 7 MB.
- A tab, line feed, form feed or carriage return in a `*splat` or `data`/`aria` key raises
  `InvalidAttributeNameError` instead of ending the attribute name, and `*{tag: …}` raises the new
  `InvalidTagNameError` when its value is not a tag name: both let data inject markup, as in Slim 5.2.2. No valid
  page changes.
- Hostile templates no longer hang or crash the compiler, `lint`, `format` or the RuboCop plugin: nested `#{`, long
  continued code and deep nesting are read in linear time, and tags nested more than 500 levels deep are a syntax
  error.
- On a hostile checkout, the CLI skips symlinks, FIFOs and devices, writes atomically and escapes control
  characters in what it prints; a malformed `.super-slim.yml` is a usage error that names the setting.
- `super-slim format` refuses a wrap of a template that doesn't compile and a move of `__LINE__`, and its check
  works on Prism 0.19 (Ruby 3.3) and Prism 2.

## [3.1.0] — 2026-11-06

A Bootstrap 5 preset for the linter, Ruby code that continues after an open bracket, and a faster formatter.

**New**
- `preset: bootstrap5` on DeprecatedClasses and DeprecatedAttributes: the Bootstrap 4 classes and component data
  attributes Bootstrap 5.3 renamed, breakpoints included (`text-md-right`). The rule's own entries go over it, and
  `~` drops one of the preset.
- A `(`, `[` or `{` that ends a line of code (`-`, `=`, `tag =`) continues it until the bracket closes, one argument
  per line; Slim refused these lines.

**Faster**
- `super-slim format` takes 3.5 s instead of 4.6 s on 7,500 templates at 120 columns.

**Fixed**
- `super-slim format` no longer refuses a trailing comma or call parentheses, and no longer takes `link_to(a) + b`
  for `link_to (a) + b`.
- In DeprecatedClasses, the longest prefix wins: `badge-promo-*` over `badge-*`.
- An empty `classes:` or `attributes:` no longer crashes the linter, and an unknown preset exits 64 with its name.

## [3.0.0] — 2026-11-05

SuperSlim is published as super-slim, the name of its command.

**Breaking**
- The gem is renamed `super-slim`: write `gem "super-slim"` in the Gemfile and `plugins: [super-slim]` in RuboCop's
  configuration. The `SuperSlim` module, `require "super_slim"`, the `super-slim` command and `.super-slim.yml` are
  unchanged.

## [2.2.0] — 2026-11-05

Six linter rules and options, `super-slim format`, and a formatter that no longer wraps a line RuboCop then refuses.

**New**
- `super-slim format` and the `format:` key of `.super-slim.yml`; `fmt` remains an alias for both.
- Every linter rule takes `include:` and `exclude:` globs.
- DeprecatedAttributes (`attributes: {old: new}`), and prefixes in DeprecatedClasses (`ml-*: ms-*`).
- UnescapedOutput (`==`, `html_safe`, `raw`, `#{{}}`), EmbeddedEngines (`forbidden_engines:`) and HardcodedText, off
  by default.

**Fixed**
- `super-slim format` keeps a line ending with an `if`, `unless`, `while`, `until` or `rescue` modifier on one line:
  wrapped, RuboCop refused it (Style/MultilineIfModifier).

## [2.1.0] — 2026-11-05

Slim's doctypes are back, for email layouts.

**New**
- `doctype transitional`, `strict` and `frameset` render the HTML 4.01 doctypes again, and XML templates take `1.1`,
  `basic`, `mobile`, `svg` and the XHTML 1.0 ones, as in Slim 5. Email layouts need `doctype transitional`:
  `<!DOCTYPE html>` switches Apple Mail and iOS Mail to standards mode, which opens a gap under the images of table
  cells.

## [2.0.1] — 2026-11-05

Two fixes to `super-slim`: braces around wrapped attributes, and `--help`.

**Fixed**
- `super-slim fmt` writes a space before `{` when it wraps attributes inside `{}` (`a.btn {`), as templates
  usually do; `(` and `[` stay attached to the tag.
- `super-slim --help`, `-h` and `help` print the usage on stdout and exit 0, after a command too
  (`super-slim fmt --help`). An unknown option, such as `fmt --chek`, fails with the usage and status 64
  instead of crashing.

## [2.0.0] — 2026-11-05

The gem takes the name SuperSlim, sheds what a Rails app doesn't need, and `super-slim fmt` wraps long lines.

**Breaking**
- The gem is renamed: `super_slim` in the Gemfile, the `SuperSlim` module, the `super-slim lint|fmt` command,
  `.super-slim.yml` and `plugins: [super_slim]` for RuboCop. Compiled templates name their variables
  `_super_slim1`, after the new name.
- No more Tilt adapter: its `require` has no replacement. Rails and `SuperSlim.compile` are unchanged.
- No more strict mode (`strict: true`): run `super-slim fmt --check` in CI instead.
- No more custom shortcuts: only `#id` and `.class`.
- Only `doctype 5`, `doctype html` and `doctype xml` remain; HTML 4 and XHTML doctypes, such as
  `doctype transitional`, raise `Invalid doctype`.

**New**
- `super-slim fmt` wraps lines longer than `fmt: max_line_length` in `.super-slim.yml`, off by default: a tag's
  attributes one per line inside `fmt: attribute_delimiters` (`"()"`, `"[]"` or `"{}"`), then the arguments of
  its Ruby code after each comma, four spaces deep when the line opens a block. A wrap is kept only when the
  compiled Ruby differs by whitespace alone.

## [1.1.0] — 2026-11-04

A RuboCop plugin that lints the Ruby inside templates with SuperSlim's own parser, and templates compiled up to 10% faster.

**New**
- A RuboCop plugin (`plugins: [super-slim]`) lints the Ruby of templates: `-` and `=` lines, code attributes, splats,
  `#{}` interpolations and `ruby:` blocks. Offenses point at their line and column in the `.slim` file, and
  autocorrection writes back into it. It replaces rubocop-slim, and with it slimi and Temple; unlike slimi, it
  also reads the output of a tag with whitespace markers and attributes (`span> title="x" = name`).

**Faster**
- Templates compile 7% faster without JIT and 10% faster with YJIT, with 11% to 16% fewer allocations (6,097
  public templates, Ruby 3.3 and 4.0). Rendering is unchanged.

**Fixed**
- `super-slim lint` reports the offenses of one line in the same order on every Ruby version.

## [1.0.0] — 2026-11-04

First stable release: a Slim 5 engine written from scratch, without Temple. 0.1.0 and 0.1.1 were previews. It
renders what Slim 5 renders with `format: :html, sort_attrs: false`, byte for byte; XML formats (`.xml`, `.rss`,
`.atom`) render as XML.

**New**
- Rails through a railtie, Tilt through a `require`, and `SuperSlim.compile` for plain Ruby.
- Every `-` and `=` stays on its template line, so backtraces point at the right one.
- `super-slim fmt`, which refuses any change to the compiled Ruby, and strict mode, which
  refuses unformatted templates at compile time.
- `super-slim lint` with 29 rules from slim-lint, haml-lint, erb_lint, Herb and eslint-plugin-jsx-a11y,
  configured in `.super-slim.yml`.
- `tailwind_classes`, off by default: class shortcuts read Tailwind class names.

**Left out**
- XHTML, `sort_attrs` and the other Temple options, the `coffee:`, `sass:`, `scss:`, `less:`, `erb:`,
  `builder:` and wiki engines, conditional comments, the `logic_less`, `translator`, `include` and `smart`
  plugins, and lambda shortcuts: each raises at compile time.

**Requires**
- Ruby 3.3 or later, every Ruby still maintained, Rails 8.0 or 8.1 for the railtie, and strscan 3.1.1 or later,
  newer than the one Ruby 3.3 ships.

[Unreleased]: https://github.com/levups/super-slim/compare/v3.14.2...HEAD
[3.14.2]: https://github.com/levups/super-slim/compare/v3.14.1...v3.14.2
[3.14.1]: https://github.com/levups/super-slim/compare/v3.14.0...v3.14.1
[3.14.0]: https://github.com/levups/super-slim/compare/v3.13.0...v3.14.0
[3.13.0]: https://github.com/levups/super-slim/compare/v3.12.1...v3.13.0
[3.12.1]: https://github.com/levups/super-slim/compare/v3.12.0...v3.12.1
[3.12.0]: https://github.com/levups/super-slim/compare/v3.11.0...v3.12.0
[3.11.0]: https://github.com/levups/super-slim/compare/v3.10.1...v3.11.0
[3.10.1]: https://github.com/levups/super-slim/compare/v3.10.0...v3.10.1
[3.10.0]: https://github.com/levups/super-slim/compare/v3.9.0...v3.10.0
[3.9.0]: https://github.com/levups/super-slim/compare/v3.8.2...v3.9.0
[3.8.2]: https://github.com/levups/super-slim/compare/v3.8.0...v3.8.2
[3.8.0]: https://github.com/levups/super-slim/compare/v3.7.0...v3.8.0
[3.7.0]: https://github.com/levups/super-slim/compare/v3.6.3...v3.7.0
[3.6.3]: https://github.com/levups/super-slim/compare/v3.6.2...v3.6.3
[3.6.2]: https://github.com/levups/super-slim/compare/v3.6.1...v3.6.2
[3.6.1]: https://github.com/levups/super-slim/compare/v3.6.0...v3.6.1
[3.6.0]: https://github.com/levups/super-slim/compare/v3.5.0...v3.6.0
[3.5.0]: https://github.com/levups/super-slim/compare/v3.4.1...v3.5.0
[3.4.1]: https://github.com/levups/super-slim/compare/v3.4.0...v3.4.1
[3.4.0]: https://github.com/levups/super-slim/compare/v3.3.0...v3.4.0
[3.3.0]: https://github.com/levups/super-slim/compare/v3.2.2...v3.3.0
[3.2.2]: https://github.com/levups/super-slim/compare/v3.2.1...v3.2.2
[3.2.1]: https://github.com/levups/super-slim/compare/v3.2.0...v3.2.1
[3.2.0]: https://github.com/levups/super-slim/compare/v3.1.1...v3.2.0
[3.1.1]: https://github.com/levups/super-slim/compare/v3.1.0...v3.1.1
[3.1.0]: https://github.com/levups/super-slim/compare/v3.0.0...v3.1.0
[3.0.0]: https://github.com/levups/super-slim/compare/v2.2.0...v3.0.0
[2.2.0]: https://github.com/levups/super-slim/compare/v2.1.0...v2.2.0
[2.1.0]: https://github.com/levups/super-slim/compare/v2.0.1...v2.1.0
[2.0.1]: https://github.com/levups/super-slim/compare/v2.0.0...v2.0.1
[2.0.0]: https://github.com/levups/super-slim/compare/v1.1.0...v2.0.0
[1.1.0]: https://github.com/levups/super-slim/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/levups/super-slim/releases/tag/v1.0.0
