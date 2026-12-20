# devalue for Ruby

Read and write [devalue](https://github.com/sveltejs/devalue) payloads in
Ruby.

devalue (about 34 million npm downloads a week) is the serializer SvelteKit
uses for page data (`__data.json`), form actions and server-rendered pages.
It keeps what JSON loses: dates, `Map`, `Set`, `bigint`, `undefined`, `NaN`,
typed arrays, and repeated or circular references. Its output looks like
this:

```json
[{"post":1},{"id":2,"title":3,"published":4,"tags":5},["BigInt","1"],"Hi",
 ["Date","2026-12-02T10:00:00.000Z"],["Set",6,7],"svelte","ruby"]
```

This gem reads that into Ruby values and writes it from them, and its
output is **the same text devalue writes**. Use it to read a SvelteKit app's
data from Ruby, or to serve data to a SvelteKit front end from Rails.

```sh
gem install devalue
```

No dependencies. Ruby 3.0+.

## Quick start

```ruby
require "devalue"

text = Devalue.stringify({ "when" => Time.utc(2026, 1, 2), "tags" => Set["a", "b"], "views" => 2**70 })
# [{"when":1,"tags":2,"views":5},["Date","2026-01-02T00:00:00.000Z"],["Set",3,4],"a","b",
#  ["BigInt","1180591620717411303424"]]

value = Devalue.parse(text)
value["when"]          # => 2026-01-02 00:00:00 UTC
value["views"] + 1     # => 1180591620717411303425
```

`Devalue.unflatten` takes JSON that is already parsed, which is what a
SvelteKit `__data.json` response holds:

```ruby
body = JSON.parse(Net::HTTP.get(URI("https://example.com/blog/hello/__data.json")))
body["nodes"].each do |node|
  data = Devalue.unflatten(node["data"]) if node["type"] == "data"
end
```

`examples/sveltekit_data.rb` runs this on a saved response.

## Types

| JavaScript                   | Ruby, writing                                    | Ruby, reading            |
|------------------------------|--------------------------------------------------|--------------------------|
| `Date`                       | `Time`, `DateTime`, `Date`                       | `Time` in UTC            |
| invalid Date                 | `Devalue::JSDate.new("")`                        | `Devalue::JSDate`        |
| `bigint`                     | `Devalue::BigInt`, any Integer beyond ±(2⁵³−1)   | `Devalue::BigInt`        |
| `undefined`                  | `Devalue::UNDEFINED`                             | `Devalue::UNDEFINED`     |
| `NaN`, `±Infinity`, `-0`     | Float                                            | Float                    |
| `Map`                        | `Devalue::JSMap`, a Hash with non-string keys    | `Devalue::JSMap`         |
| `Set`                        | `Devalue::JSSet`, `Set`                          | `Devalue::JSSet`         |
| array holes                  | `Devalue::HOLE` in an Array                      | `Devalue::HOLE`          |
| very sparse array            | `Devalue::SparseArray.new(length, {i => v})`     | `Devalue::SparseArray`   |
| `RegExp`                     | `Devalue::JSRegExp`, `Regexp`                    | `Devalue::JSRegExp`      |
| `URL`, `URLSearchParams`     | `URI`, `Devalue::URL`, `Devalue::URLSearchParams` | `Devalue::URL` / `URLSearchParams` |
| boxed `Object(5)`            | `Devalue::Boxed.new(5)`                          | `Devalue::Boxed`         |
| `Object.create(null)`        | `Devalue::NullObject` (a Hash)                   | `Devalue::NullObject`    |
| typed arrays, `DataView`     | `Devalue::TypedArray`                            | `Devalue::TypedArray`    |
| `ArrayBuffer`                | `Devalue::ArrayBuffer`                           | `Devalue::ArrayBuffer`   |
| `Temporal.*`                 | `Devalue::Temporal.new(kind, text)`              | `Devalue::Temporal`      |
| plain object / array         | Hash with String or Symbol keys, Array, Struct   | Hash (String keys), Array |

Typed arrays keep their buffer: two views of one `ArrayBuffer` still share it
after a round trip. `Devalue::TypedArray.of("Float32Array", [1.5])` makes
one, `to_a` reads the numbers and `bytes` the bytes.

`JSMap` and `JSSet` keep insertion order and follow JavaScript's rules: only
strings, numbers, booleans, `nil` and bigints match by value; everything else
matches by identity. Repeated values are written once and point to the same
object when read back, and cycles work.

## Custom types

Reducers and revivers work as in devalue:

```ruby
Vector = Struct.new(:x, :y)

text = Devalue.stringify(Vector.new(1, 2), { "Vector" => ->(v) { v.is_a?(Vector) && [v.x, v.y] } })
# [["Vector",1],[2,3],1,2]
Devalue.parse(text, { "Vector" => ->(xy) { Vector.new(*xy) } })   # => #<struct Vector x=1, y=2>
```

A reducer returns something truthy for values of its type and something
falsy otherwise. Unregistered Structs are written as plain objects; other
objects raise `Devalue::Error`, whose `path` says where the value was
(`.users[0].avatar`).

## Safety

- Output is safe inside a `<script>` tag: `<`, U+2028 and U+2029 are escaped,
  as devalue does.
- `parse` refuses `__proto__` keys and invalid structure ("Invalid input"),
  and a sparse array's declared length never allocates memory.

## Compatibility

- Format: devalue 6 (`stringify` / `parse` / `unflatten`); `uneval`, which
  writes JavaScript source, is not included.
- Tested against devalue 6.0.4 on Node 22: thousands of random values with
  holes, sparse arrays, typed array views, boxed values, null-prototype
  objects, odd keys and shared references are written by JavaScript and
  re-written by Ruby byte for byte, and the other way round.
- Ruby's `Regexp::MULTILINE` (dot matches newline) is JavaScript's `s` flag.

## Development

```sh
bundle install
(cd test/js && npm install)    # devalue, for the cross-language tests
bundle exec rake test
```

Without Node the cross-language tests are skipped; `DEVALUE_REQUIRE_JS=1`
makes them required (CI sets it).

## License

MIT. This gem is a port of devalue by Rich Harris and contributors (MIT). It
is not affiliated with the devalue or Svelte projects.
