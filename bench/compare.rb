# frozen_string_literal: true

# Compiles and renders the same blog page with SuperSlim, Slim, Haml, Erubi and Herb, checks they all render
# the same HTML, and writes the numbers the site shows to docs/benchmarks.json.
#   rake bench                                    # what to run before each release
#   SUPER_SLIM_CORPUS=~/app/views rake bench           # adds the compile time of a whole app's .slim templates
# With corpus/cache fetched (rake corpus:fetch), it also times the public corpus, and super-slim lint and format there
# against slim-lint when slim-lint is installed (SKIP_SLIM_LINT=1 leaves it out).
require "benchmark/ips"
require "digest"
require "erubi"
require "haml"
require "herb"
require "herb/engine"
require "etc"
require "json"
require "shellwords"
require "slim"
require "super_slim"

SOURCE_DIRECTORY = File.join(__dir__, "compare")
OUTPUT_PATH = File.expand_path("../docs/benchmarks.json", __dir__)
BENCHMARK_SECONDS = Integer(ENV.fetch("BENCHMARK_SECONDS", 5))

PUBLIC_CORPUS_DIRECTORY = File.expand_path("../corpus/cache", __dir__)

# slim-lint runs outside the bundle, which doesn't have it.
def unbundled(&)
  defined?(Bundler) ? Bundler.with_unbundled_env(&) : yield
end

# Through base:, so a directory named like `app[v2]` isn't read as a pattern.
def slim_paths(directory)
  Dir.glob("**/*.slim", base: directory).map { File.join(directory, _1) }
end

# The templates of a corpus that both engines compile: the only ones a compile time can compare.
def corpus_templates(directory)
  slim_engine = Slim::Engine.new(format: :html, sort_attrs: false)
  templates = slim_paths(directory).map { File.read(_1) }.select do |source|
    SuperSlim.compile(source, file: "corpus.slim") && slim_engine.call(source)
  rescue StandardError, ScriptError
    false
  end
  # A corpus with nothing to compile would put 0 ms over 0 ms on the home page.
  abort "#{directory}: no .slim template that both engines compile" if templates.empty?
  templates
end

# Everything a run needs is checked before any timing, so a mistake stops it at once rather than after minutes.
app_corpus = ENV["SUPER_SLIM_CORPUS"].to_s.strip
app_corpus = app_corpus.empty? ? nil : File.expand_path(app_corpus)
abort "SUPER_SLIM_CORPUS=#{ENV["SUPER_SLIM_CORPUS"]} is not a directory: give one app's views" if app_corpus && !File.directory?(app_corpus)
app_templates = corpus_templates(app_corpus) if app_corpus
public_templates = corpus_templates(PUBLIC_CORPUS_DIRECTORY) if File.directory?(PUBLIC_CORPUS_DIRECTORY)

# slim-lint is timed on the public corpus only, so it is looked up only when that corpus is there.
# Through sh: `command` is a shell builtin, with no executable of that name on Linux.
if File.directory?(PUBLIC_CORPUS_DIRECTORY) && ENV["SKIP_SLIM_LINT"] != "1"
  slim_lint = unbundled { IO.popen(["sh", "-c", "command -v slim-lint"], &:read).strip }
  slim_lint = nil if slim_lint.empty?
end
if slim_lint
  # A binstub whose gem is gone, or a version manager's shim for another Ruby, still answers `command -v`.
  hint = "gem install slim_lint for this Ruby, or SKIP_SLIM_LINT=1"
  begin
    slim_lint_output = unbundled { IO.popen([slim_lint, "--version"], &:read) }
  rescue SystemCallError => exception
    abort "#{slim_lint} --version: #{exception.message}: #{hint}"
  end
  abort "#{slim_lint} --version: #{$?}: #{hint}" unless $?.success?
  slim_lint_version = slim_lint_output[/\d[\d.]*/] or abort "#{slim_lint} --version printed no version: #{slim_lint_output.inspect}"
end

Engine = Data.define(:name, :version, :source_file, :compiler)
ENGINES = [
  Engine.new("SuperSlim", SuperSlim::VERSION, "page.slim", ->(source) { SuperSlim.compile(source, file: "page.slim") }),
  Engine.new("Slim", Slim::VERSION, "page.slim", ->(source) { Slim::Engine.new(format: :html, sort_attrs: false).call(source) }),
  Engine.new("Haml", Haml::VERSION, "page.haml", ->(source) { Haml::Engine.new.call(source) }),
  Engine.new("Erubi", Erubi::VERSION, "page.html.erb", ->(source) { Erubi::Engine.new(source, escape: true).src }),
  Engine.new("Herb", Herb::VERSION, "page.html.erb", ->(source) { Herb::Engine.new(source, escape: true).src })
].freeze

class Page
  def initialize(title:, posts:)
    @title = title
    @posts = posts
  end

  attr_reader :title, :posts
end

page = Page.new(
  title: "Posts & comments",
  posts: Array.new(24) do |index|
    {id: index, title: "Hello <World> no. #{index}", url: "/posts/#{index}", image: "/images/#{index}.webp",
     comments: "1,299", featured: index.even?, draft: (index % 5).zero?, tags: (index % 3).zero? ? %w[new popular] : []}
  end
)

source_by_engine = ENGINES.to_h { |engine| [engine, File.read(File.join(SOURCE_DIRECTORY, engine.source_file))] }
render_method_by_engine = ENGINES.to_h do |engine|
  method_name = :"render_#{engine.name.downcase.tr(" ", "_")}"
  Page.class_eval("def #{method_name}\n#{engine.compiler.call(source_by_engine[engine])}\nend", __FILE__, __LINE__)
  [engine, method_name]
end

html_by_engine = ENGINES.to_h { |engine| [engine, page.public_send(render_method_by_engine[engine]).gsub(/>\s+</, "><").strip] }
reference_html = html_by_engine[ENGINES.first]
html_by_engine.each do |engine, html|
  next if html == reference_html

  offset = [(0...html.size).find { |index| html[index] != reference_html[index] } - 60, 0].max
  raise "#{engine.name} renders different HTML than SuperSlim:\n  #{reference_html[offset, 120]}\n  #{html[offset, 120]}"
end

def allocations_per_call(times = 100, &block)
  yield
  allocations = GC.stat(:total_allocated_objects)
  times.times { yield }
  (GC.stat(:total_allocated_objects) - allocations) / times
end

def iterations_per_second(engines, &block)
  report = Benchmark.ips(quiet: true) do |benchmark|
    benchmark.config(time: BENCHMARK_SECONDS, warmup: 2)
    engines.each { |engine| benchmark.report(engine.name) { yield(engine) } }
  end
  report.entries.to_h { |entry| [entry.label, entry.stats.central_tendency.round] }
end

compiles_per_second = iterations_per_second(ENGINES) { |engine| engine.compiler.call(source_by_engine[engine]) }
renders_per_second = iterations_per_second(ENGINES) { |engine| page.public_send(render_method_by_engine[engine]) }

results = {
  measured_on: Time.now.strftime("%F"),
  ruby: RUBY_DESCRIPTION,
  yjit: defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?,
  page: "#{page.posts.size} post cards, #{html_by_engine[ENGINES.first].bytesize} bytes of HTML",
  engines: ENGINES.map do |engine|
    {
      name: engine.name,
      version: engine.version,
      compiles_per_second: compiles_per_second.fetch(engine.name),
      compile_allocations: allocations_per_call { engine.compiler.call(source_by_engine[engine]) },
      renders_per_second: renders_per_second.fetch(engine.name),
      render_allocations: allocations_per_call { page.public_send(render_method_by_engine[engine]) }
    }
  end
}

results[:html_sha256] = {"Slim" => Digest::SHA256.hexdigest(page.public_send(render_method_by_engine[ENGINES[1]])),
                          "SuperSlim" => Digest::SHA256.hexdigest(page.public_send(render_method_by_engine[ENGINES[0]]))}

def median_seconds(runs, &block)
  timings = Array.new(runs) do
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
  end
  timings.sort[runs / 2]
end

def compile_timings(templates)
  slim_engine = Slim::Engine.new(format: :html, sort_attrs: false)
  compile_corpus = {
    "SuperSlim" => -> { templates.each { SuperSlim.compile(_1, file: "corpus.slim") } },
    "Slim" => -> { templates.each { slim_engine.call(_1) } }
  }
  engines = compile_corpus.map do |name, compile|
    2.times { compile.call }
    # A small app compiles in a few milliseconds: each sample repeats the corpus until it lasts 100 ms or more,
    # and times under 100 ms keep three significant digits, so rounding doesn't move the ratio.
    passes = (0.1 / median_seconds(3, &compile)).ceil.clamp(1, 1000)
    milliseconds = median_seconds(7) { passes.times { compile.call } } / passes * 1000
    {name:, milliseconds: (milliseconds < 100) ? milliseconds.round(2 - Math.log10(milliseconds).floor) : milliseconds.round, allocations: allocations_per_call(1, &compile)}
  end
  {templates: templates.size, engines:}
end

corpora = []
corpora << {label: "A production Rails app", **compile_timings(app_templates)} if app_templates
if public_templates
  application_count = Dir.children(PUBLIC_CORPUS_DIRECTORY).count { File.directory?(File.join(PUBLIC_CORPUS_DIRECTORY, _1)) }
  corpora << {label: "#{application_count} open-source projects", **compile_timings(public_templates)}
end
results[:corpora] = corpora

# Wall time, and CPU time across processes: super-slim spreads templates over every core, slim-lint uses one.
# `ok` lists the exit statuses of a full run; any other means the run stopped early and its time would look like a win.
# Exit status 1 is also an uncaught exception for super-slim, so its lint is checked once more below, through JSON.
def command_timing(name, *command, ok:, env: {}, hint: nil)
  run = lambda do
    system(env, *command, out: File::NULL, err: File::NULL)
    next if ok.include?($?.exitstatus)
    abort ["#{name}: #{$?}, not #{ok.join(" or ")}: run #{Shellwords.join(command)} to see why", hint].compact.join(", or ")
  end
  run.call
  cpu_before = Process.times
  wall_seconds = median_seconds(3, &run)
  cpu_after = Process.times
  cpu_seconds = (cpu_after.cutime + cpu_after.cstime - cpu_before.cutime - cpu_before.cstime) / 3
  {name:, milliseconds: (wall_seconds * 1000).round, cpu_milliseconds: (cpu_seconds * 1000).round}
end

if File.directory?(PUBLIC_CORPUS_DIRECTORY)
  super_slim = [RbConfig.ruby, "--yjit", File.expand_path("../exe/super-slim", __dir__)]
  # A full lint run prints one JSON array; a crash or a dead worker prints none, though it exits 1 like offenses do.
  lint_output = IO.popen([*super_slim, "lint", "--format", "json", PUBLIC_CORPUS_DIRECTORY], err: File::NULL, &:read)
  begin
    JSON.parse(lint_output).is_a?(Array) or raise JSON::ParserError
  rescue JSON::ParserError
    abort "super-slim lint did not finish: run #{Shellwords.join([*super_slim, "lint", PUBLIC_CORPUS_DIRECTORY])} to see why"
  end
  # 1: offenses found, templates left to format.
  tools = [
    command_timing("super-slim lint", *super_slim, "lint", PUBLIC_CORPUS_DIRECTORY, ok: [0, 1]),
    command_timing("super-slim format --check", *super_slim, "format", "--check", PUBLIC_CORPUS_DIRECTORY, ok: [0, 1])
  ]
  if slim_lint
    # 65: lints found. With YJIT, like super-slim: its binstub would run without.
    tools << unbundled do
      command_timing("slim-lint #{slim_lint_version}", slim_lint, "--exclude-linter", "RuboCop", PUBLIC_CORPUS_DIRECTORY,
        ok: [0, 65], env: {"RUBY_YJIT_ENABLE" => "1"}, hint: "SKIP_SLIM_LINT=1 to leave it out")
    end
  end
  results[:tools] = {templates: slim_paths(PUBLIC_CORPUS_DIRECTORY).size, processors: Etc.nprocessors, commands: tools}
end

File.write(OUTPUT_PATH, "#{JSON.pretty_generate(results)}\n")
puts File.read(OUTPUT_PATH)
