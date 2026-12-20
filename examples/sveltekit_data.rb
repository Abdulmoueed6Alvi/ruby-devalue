# frozen_string_literal: true

# Reads the data a SvelteKit page loads, the way the browser does. SvelteKit
# serves a page's load data at <page>/__data.json; each node's "data" is a
# devalue payload that is already parsed JSON, so Devalue.unflatten reads it.
# This works on a saved response, without a network call:
#
#   ruby -Ilib examples/sveltekit_data.rb

require "json"
require "set"
require "devalue"

response = '{"type":"data","nodes":[{"type":"data","data":[{"post":1},{"id":2,"title":3,"published":4,"tags":5},' \
           '["BigInt","1"],"Hi",["Date","2026-12-02T10:00:00.000Z"],["Set",6,7],"svelte","ruby"],"uses":{}}]}'

JSON.parse(response)["nodes"].each do |node|
  next unless node["type"] == "data"

  post = Devalue.unflatten(node["data"])["post"]
  puts "#{post['title']} #{post['id'].to_i} #{post['published'].iso8601} #{post['tags'].to_a.sort.join(', ')}"
end

# And the other way: page data for a SvelteKit front end from a Ruby backend.
puts Devalue.stringify({ "post" => { "id" => Devalue::BigInt.new(2), "tags" => Set["new"] } })
