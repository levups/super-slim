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
require "tmpdir"
require "fileutils"
require "slim"
require "super_slim"
require "super_slim/cli"

SOURCE_DIRECTORY = File.join(__dir__, "compare")
OUTPUT_PATH = File.expand_path("../docs/benchmarks.json", __dir__)
BENCHMARK_SECONDS = Integer(ENV.fetch("BENCHMARK_SECONDS", 5))
# The published times are those of the default: one worker per core.
ENV.delete("SUPER_SLIM_JOBS")

PUBLIC_CORPUS_DIRECTORY = File.expand_path("../corpus/cache", __dir__)

# slim-lint runs outside the bundle, which doesn't have it.
def unbundled(&)
  defined?(Bundler) ? Bundler.with_unbundled_env(&) : yield
end

# The templates super-slim lint reads in a directory: regular files outside the directories it skips, so the
# template count matches what the tools are timed on. With `skip: false`, every .slim file outside hidden directories,
# symlinked files included, as the compile corpus takes them. Through base:, so `app[v2]` isn't read as a pattern.
def slim_paths(directory, skip: true)
  paths = Dir.glob("**/*.slim", base: directory)
  paths = paths.reject { _1.match?(SuperSlim::CLI::SKIPPED_DIRECTORIES) } if skip
  paths.map { File.join(directory, _1) }.select { skip ? File.lstat(_1).file? : File.file?(_1) }
end

# The templates of a corpus that both engines compile: the only ones a compile time can compare.
# A template that can't be read stops the run; only a compile error leaves it out.
def corpus_templates(directory)
  slim_engine = Slim::Engine.new(format: :html, sort_attrs: false)
  templates = slim_paths(directory, skip: false).map { File.read(_1) }.select do |source|
    SuperSlim.compile(source, file: "corpus.slim") && slim_engine.call(source)
  rescue StandardError, ScriptError, SystemStackError
    false
  end
  # A corpus with nothing to compile would put 0 ms over 0 ms on the home page.
  abort "#{directory}: no .slim template that both engines compile" if templates.empty?
  templates
end

# What a run needs is checked before any timing, so a mistake stops it at once rather than after minutes.
# The corpora are only looked at, not compiled: that would warm the JIT before the one-page measures.
app_corpus = ENV["SUPER_SLIM_CORPUS"].to_s.strip
app_corpus = app_corpus.empty? ? nil : File.expand_path(app_corpus)
abort "SUPER_SLIM_CORPUS=#{ENV["SUPER_SLIM_CORPUS"]} is not a directory: give one app's views" if app_corpus && !File.directory?(app_corpus)
abort "SUPER_SLIM_CORPUS=#{ENV["SUPER_SLIM_CORPUS"]} has no .slim template" if app_corpus && slim_paths(app_corpus, skip: false).empty?
public_corpus = PUBLIC_CORPUS_DIRECTORY if File.directory?(PUBLIC_CORPUS_DIRECTORY)
if public_corpus && slim_paths(public_corpus, skip: false).empty?
  abort "#{public_corpus} has no .slim template: rerun rake corpus:fetch, or delete it to bench without it"
end
# slim-lint is timed on the public corpus only, so it is looked up only when that corpus is there.
# Through sh: `command` is a shell builtin, with no executable of that name on Linux.
if public_corpus && ENV["SKIP_SLIM_LINT"] != "1"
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

  # RUBY_YJIT_ENABLE is ignored without a word by a Ruby built without YJIT, which slim-lint's shim may reach:
  # asked of slim-lint's own Ruby, through RUBYOPT, since its binstub or shim picks the interpreter.
  probe = File.join(Dir.mktmpdir("super-slim-bench-yjit"), "probe.rb")
  File.write(probe, %(warn "yjit=\#{defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?}"\n))
  yjit = unbundled do
    IO.popen({"RUBY_YJIT_ENABLE" => "1", "RUBYOPT" => "-r#{probe}"}, [slim_lint, "--version"], err: [:child, :out], &:read)
  end
  FileUtils.rm_rf(File.dirname(probe))
  abort "#{slim_lint} runs without YJIT, so it can't be compared with super-slim: #{hint}" unless yjit.include?("yjit=true")

  # slim-lint walks every file, hidden and vendored ones included, where super-slim skips some: the two would lint
  # different sets, and the CPU comparison would flatter super-slim.
  slim_lint_files = Dir.glob("**/*", File::FNM_DOTMATCH, base: public_corpus).select do
    File.extname(_1) == ".slim" && File.file?(File.join(public_corpus, _1))
  end
  skipped = slim_lint_files - slim_paths(public_corpus).map { _1.delete_prefix("#{public_corpus}/") }
  unless skipped.empty?
    abort "#{public_corpus}: super-slim skips #{skipped.size} templates slim-lint would lint, remove them or SKIP_SLIM_LINT=1:\n" +
      skipped.first(5).join("\n")
  end
end

# An uncaught exception, a dead Parallel worker's among them, ends with this on stderr (a backtick before Ruby 3.4).
BACKTRACE = /:in [`'].*\(\w+(?:::\w+)*\)$|^\tfrom /

# The commands timed on the public corpus. `ok` lists the exit statuses of a full run: super-slim exits 1 when it
# finds offenses or templates to format, slim-lint 65 when it finds lints. super-slim exits 1 on a crash too, and
# turns an exception in a template into an [Error] offense (lint) or a refused line naming its class (format):
# `crash` matches those in the output. slim-lint runs with YJIT, like super-slim: its binstub would run without.
Tool = Data.define(:name, :command, :ok, :crash, :environment, :unbundled, :hint)
super_slim = [RbConfig.ruby, "--yjit", File.expand_path("../exe/super-slim", __dir__)]
tools = []
if public_corpus
  tools << Tool.new("super-slim lint", [*super_slim, "lint", public_corpus], [0, 1],
    Regexp.union(BACKTRACE, /: \[Error\] /), {}, false, nil)
  # A refusal of the formatter's own says only why; any other exception comes with its class, `Errno::EACCES: ` too.
  tools << Tool.new("super-slim format --check", [*super_slim, "format", "--check", public_corpus], [0, 1],
    Regexp.union(BACKTRACE, /\.slim: (?:[A-Z]\w*::)*[A-Z]\w*: /), {}, false, nil)
end
if slim_lint
  tools << Tool.new("slim-lint #{slim_lint_version}", [slim_lint, "--exclude-linter", "RuboCop", public_corpus], [0, 65],
    BACKTRACE, {"RUBY_YJIT_ENABLE" => "1"}, true, "SKIP_SLIM_LINT=1 to leave it out")
end
TOOL_OUTPUT_DIRECTORY = Dir.mktmpdir("super-slim-bench")
at_exit { FileUtils.rm_rf(TOOL_OUTPUT_DIRECTORY) }
TOOL_STDOUT = File.join(TOOL_OUTPUT_DIRECTORY, "stdout")
TOOL_STDERR = File.join(TOOL_OUTPUT_DIRECTORY, "stderr")

# One run of a tool, its output kept apart so lines don't interleave; returns its wall time, without the check.
def run_tool(tool)
  run = -> { system(tool.environment, *tool.command, out: [TOOL_STDOUT, "w"], err: [TOOL_STDERR, "w"]) }
  started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  tool.unbundled ? unbundled(&run) : run.call
  seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
  check_tool_run(tool, $?)
  seconds
end

# A run that stopped early, or skipped its templates, would publish a time that looks like a win.
def check_tool_run(tool, status)
  output = [TOOL_STDOUT, TOOL_STDERR].flat_map { File.read(_1, mode: "rb:UTF-8").scrub.lines(chomp: true) }
  crashes = output.grep(tool.crash)
  return if tool.ok.include?(status.exitstatus) && crashes.empty?

  rerun = [*tool.environment.map { |name, value| "#{name}=#{Shellwords.escape(value)}" }, *("bundle exec" if defined?(Bundler) && !tool.unbundled), Shellwords.join(tool.command)].join(" ")
  abort [
    "#{tool.name}: #{status}, did not finish:", *crashes.first(5), *output.last(10),
    "Run #{rerun} to see why#{", or #{tool.hint}" if tool.hint}"
  ].join("\n")
end
tools.each { run_tool(_1) }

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
  compile_corpus.each_value { |compile| 2.times { compile.call } }
  # A small app compiles in a few milliseconds: each sample repeats the corpus up to 1,000 times, until the faster
  # engine takes 100 ms, and both engines repeat it as many times. Times under 100 ms keep three significant digits,
  # so rounding doesn't move the ratio. The clock can read 0 s for a tiny corpus, hence the floors.
  fastest = compile_corpus.values.map { median_seconds(3, &_1) }.min
  passes = (0.1 / [fastest, 1e-6].max).ceil.clamp(1, 1000)
  engines = compile_corpus.map do |name, compile|
    milliseconds = [median_seconds(7) { passes.times { compile.call } } / passes * 1000, 0.001].max
    {name:, milliseconds: (milliseconds < 100) ? milliseconds.round(2 - Math.log10(milliseconds).floor) : milliseconds.round, allocations: allocations_per_call(1, &compile)}
  end
  {templates: templates.size, engines:}
end

corpora = []
corpora << {label: "A production Rails app", **compile_timings(corpus_templates(app_corpus))} if app_corpus
if public_corpus
  application_count = Dir.children(public_corpus).count { File.directory?(File.join(public_corpus, _1)) }
  corpora << {label: "#{application_count} open-source projects", **compile_timings(corpus_templates(public_corpus))}
end
results[:corpora] = corpora

# Wall time, and CPU time across processes: super-slim spreads templates over every core, slim-lint uses one.
# One discarded run first, as the check run is minutes behind. Every timed run is checked, outside its time.
def tool_timing(tool)
  run_tool(tool)
  cpu_before = Process.times
  wall_seconds = Array.new(3) { run_tool(tool) }.sort[1]
  cpu_after = Process.times
  cpu_seconds = (cpu_after.cutime + cpu_after.cstime - cpu_before.cutime - cpu_before.cstime) / 3
  {name: tool.name, milliseconds: (wall_seconds * 1000).round, cpu_milliseconds: (cpu_seconds * 1000).round}
end

if public_corpus
  results[:tools] = {templates: slim_paths(public_corpus).size, processors: Etc.nprocessors, commands: tools.map { tool_timing(_1) }}
end

File.write(OUTPUT_PATH, "#{JSON.pretty_generate(results)}\n")
puts File.read(OUTPUT_PATH)
