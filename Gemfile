# frozen_string_literal: true

source "https://rubygems.org"

gemspec

group :development, :test do
  gem "actionpack", *@rails # gemfiles/rails_8_0.gemfile sets it
  gem "actionview", *@rails
  gem "benchmark-ips"
  gem "erubi"
  gem "haml"
  # C extensions JRuby cannot build: the head job's JRuby runs install the rest.
  gem "herb", platforms: :mri
  gem "markly", platforms: :mri
  gem "minitest"
  gem "ostruct"
  gem "railties", *@rails
  gem "rake"
  gem "rubocop-performance", require: false
  gem "standard", require: false
  gem "slim", "5.2.2"
  gem "stackprof", platforms: :mri
  gem "tilt"
end

group :development do
  gem "rouge", "5.1.0" # pinned: docs:highlight:check compares its output with the committed pages
  gem "nokogiri", "1.19.7" # pinned: docs:llms:check compares its output with the committed files
end
