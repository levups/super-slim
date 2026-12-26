# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"

class CompilationBenchmarkTest < Minitest::Test
  def test_memory_includes_templates_with_quoted_attributes
    assert_includes benchmark_output("memory"), "1 of 1 templates compiled by both engines"
  end

  def test_corpus_includes_templates_with_quoted_attributes
    assert_includes benchmark_output("corpus"), "1 templates compiled by both, timed below"
  end

  private

  def benchmark_output(benchmark)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "post.html.slim"), 'a title="Hello & bye" Link')
      output, error, status = Open3.capture3(RbConfig.ruby, "-Ilib", "bench/#{benchmark}.rb", dir, chdir: File.expand_path("..", __dir__))
      assert status.success?, error
      output
    end
  end
end
