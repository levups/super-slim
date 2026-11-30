# frozen_string_literal: true

# Prints one digest of SuperSlim's compiled Ruby per template, to prove a refactoring leaves every output unchanged.
# Run this checkout's copy against each build, so both list the same templates:
#   diff <(ruby -I<baseline>/lib bench/compiled_digests.rb path/to/app) <(ruby -Ilib bench/compiled_digests.rb path/to/app)
require "digest"
require "super_slim"

Dir.glob("**/*.slim", base: ARGV.fetch(0)).map { File.join(ARGV.fetch(0), _1) }.select { File.lstat(_1).file? }.sort.each do |path|
  code = begin
    SuperSlim.compile(File.read(path), file: path, rails: true, html_safe: true)
  rescue SuperSlim::Error => exception
    exception.message
  end
  puts "#{Digest::SHA256.hexdigest(code)[0, 16]} #{path}"
end
