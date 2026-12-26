# frozen_string_literal: true

# Memory an app's compiled templates take, Slim against SuperSlim, each engine in a process of its own:
#   bundle exec ruby -Ilib bench/memory.rb path/to/app
# Keeps the .html.slim templates both engines compile to valid Ruby, defines one method per template as Action View
# does, then reports the resident memory they add and the size of their bytecode (instruction sequences).
# With use_html_safe, Slim calls html_safe? on quoted attributes at compile time.
require "active_support/core_ext/string/output_safety"
require "objspace"
require "rbconfig"
require "tempfile"

def rss_kb = Integer(`ps -o rss= -p #{Process.pid}`)

def settle
  3.times { GC.start(full_mark: true, immediate_sweep: true) }
  GC.compact
end

def compiler(engine)
  if engine == "slim"
    require "slim"
    Temple::Generators::RailsOutputBuffer.set_options(capture_generator: Temple::Generators::StringBuffer)
    Slim::Engine.remove :StaticAnalyzer
    slim = Slim::Engine.new(sort_attrs: false, pretty: false, generator: Temple::Generators::RailsOutputBuffer,
      disable_capture: true, use_html_safe: true)
    ->(_path, source) { slim.call(source) }
  else
    require "super_slim"
    ->(path, source) { SuperSlim.compile(source, file: path, rails: true, html_safe: true) }
  end
end

def method_source(name, code) = "def #{name}(local_assigns, output_buffer)\n#{code}\nend"

def iseq_bytes(views)
  views.instance_methods(false).sum do |name|
    stack = [RubyVM::InstructionSequence.of(views.instance_method(name))]
    total = 0
    until stack.empty?
      iseq = stack.pop
      total += ObjectSpace.memsize_of(iseq)
      iseq.each_child { stack << _1 }
    end
    total
  end
end

mode, argument = ARGV
case mode
when "slim", "super_slim"
  paths = File.readlines(argument, chomp: true)
  compile = compiler(mode)
  settle
  before = rss_kb
  views = Module.new
  paths.each_with_index { |path, index| views.module_eval(method_source("_t#{index}", compile.call(path, File.read(path))), path, 0) }
  settle
  puts format("%-10s  RSS +%6.1f MB  bytecode %5.1f MB", (mode == "slim") ? "Slim" : "SuperSlim", (rss_kb - before) / 1024.0,
    iseq_bytes(views) / 1024.0 / 1024)
else
  directory = mode
  compilers = %w[slim super_slim].map { compiler(_1) }
  all = Dir.glob("**/*.html.slim", base: directory).sort.map { File.join(directory, _1) }
  both = all.select do |path|
    source = File.read(path)
    compilers.all? { |compile| RubyVM::InstructionSequence.compile(method_source("_t", compile.call(path, source))) }
  rescue StandardError, LoadError, SyntaxError
    false
  end
  puts "#{both.size} of #{all.size} templates compiled by both engines"
  Tempfile.create("templates") do |list|
    list.puts(both)
    list.flush
    %w[slim super_slim].each do |engine|
      system(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), __FILE__, engine, list.path, exception: true)
    end
  end
end
