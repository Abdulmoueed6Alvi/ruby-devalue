# frozen_string_literal: true

require_relative "devalue/version"
require_relative "devalue/types"
require_relative "devalue/json_text"
require_relative "devalue/stringify"
require_relative "devalue/parse"

# Reads and writes devalue payloads (https://github.com/sveltejs/devalue), the
# format SvelteKit uses for page data and form actions: dates, Maps, Sets,
# bigints, undefined, NaN, typed arrays and repeated or circular references.
#
#   Devalue.stringify({ "when" => Time.utc(2026, 1, 2), "tags" => Set["a"] })
#   # => '[{"when":1,"tags":2},["Date","2026-01-02T00:00:00.000Z"],["Set",3],"a"]'
module Devalue
  module_function

  # Turns +value+ into a JSON string that devalue.parse (or Devalue.parse)
  # reads. +reducers+ maps a type name to a callable that returns something
  # truthy for values of that type (written as [name, that]), as in devalue.
  def stringify(value, reducers = {})
    Stringifier.new(value, reducers).run
  end

  # Rebuilds a value written by devalue.stringify. +revivers+ maps a custom
  # type name to a callable that rebuilds it from its reducer's output.
  def parse(text, revivers = {})
    unflatten(JSONText.parse(text), revivers)
  end

  # Rebuilds a value from devalue's already-parsed JSON (such as a SvelteKit
  # __data.json node's "data").
  def unflatten(parsed, revivers = {})
    Unflattener.run(parsed, revivers)
  end
end
