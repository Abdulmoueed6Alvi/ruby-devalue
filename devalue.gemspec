# frozen_string_literal: true

require_relative "lib/devalue/version"

Gem::Specification.new do |spec|
  spec.name = "devalue"
  spec.version = Devalue::VERSION
  spec.authors = ["Abdul Moueed Alvi"]
  spec.summary = "Read and write devalue payloads (SvelteKit page data) in Ruby: dates, Maps, Sets, bigints, typed arrays and repeated references."
  spec.description = "A Ruby port of devalue, the serializer SvelteKit uses for page data and form actions. Writes " \
                     "and reads Time, Set, Hash, big Integers, undefined, NaN, array holes, typed arrays and shared or " \
                     "circular references, byte for byte compatible with the JavaScript library."
  spec.homepage = "https://github.com/Abdulmoueed6Alvi/ruby-devalue"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.0"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb"] + %w[README.md LICENSE CHANGELOG.md]
  spec.require_paths = ["lib"]
end
