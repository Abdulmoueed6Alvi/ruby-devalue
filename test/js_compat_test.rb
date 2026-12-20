# frozen_string_literal: true

# Compares this gem with devalue 6.0.4, the JavaScript library it ports, by
# running test/js/compat.mjs with Node.js. Skipped when Node.js or the npm
# package are missing (install with: cd test/js && npm install). Set
# DEVALUE_REQUIRE_JS=1 to make a missing setup an error, as CI does.

require_relative "test_helper"
require "open3"

class JsCompatTest < Minitest::Test
  JS_DIR = File.expand_path("js", __dir__)
  HAVE_JS = system("node --version", out: File::NULL, err: File::NULL) &&
            File.directory?(File.join(JS_DIR, "node_modules", "devalue"))
  CASES = Integer(ENV.fetch("DEVALUE_RANDOM_CASES", "400"))

  Vector = Struct.new(:x, :y)
  REDUCERS = { "Vector" => ->(v) { v.is_a?(Vector) && [v.x, v.y] } }.freeze
  REVIVERS = { "Vector" => ->(xy) { Vector.new(xy[0], xy[1]) } }.freeze

  KEYS = ["a", "b", "x.y", "0", "7", "10", "01", "é", "", "$id", "<"].freeze
  STRINGS = ["", "hello", "<script>", "ü", "😀", "line\nbreak", '"q"', "\u2028\u2029", "\\"].freeze

  def setup
    return if HAVE_JS
    raise "Node.js and test/js/node_modules are required (DEVALUE_REQUIRE_JS=1)" if ENV["DEVALUE_REQUIRE_JS"] == "1"

    skip "node or devalue not installed in test/js"
  end

  def run_js(input, *args)
    out, err, status = Open3.capture3("node", "compat.mjs", *args, stdin_data: input, chdir: JS_DIR)
    raise "node failed: #{err}" unless status.success?

    JSON.parse(out)
  end

  def rewrite(text)
    Devalue.stringify(Devalue.parse(text, REVIVERS), REDUCERS)
  rescue ArgumentError
    nil
  end

  def test_ruby_rewrites_javascript_output_byte_for_byte
    fixtures = run_js("", "fixtures", CASES.to_s)
    expected = run_js(JSON.generate(fixtures.map { |f| f["text"] }), "roundtrip")
    failures = fixtures.zip(expected).filter_map do |f, want|
      got = rewrite(f["text"])
      [f["name"], f["text"], want, got] unless got == want
    end
    assert_empty failures.first(3), "#{failures.size} of #{fixtures.size} cases differ"
  end

  def test_handpicked_values_read_as_expected
    by_name = run_js("", "fixtures", "0").to_h { |f| [f["name"], f["text"]] }
    assert_equal Time.utc(2026, 12, 20, 6, 30, Rational(15_123, 1000)), Devalue.parse(by_name["date"])
    assert_equal Devalue::JSDate.new(""), Devalue.parse(by_name["invalid-date"])
    cyclic = Devalue.parse(by_name["cycle"])
    assert_same cyclic, cyclic["self"]
    assert_equal [1, Devalue::HOLE, 3, Devalue::HOLE], Devalue.parse(by_name["holes"])
    sparse = Devalue.parse(by_name["sparse"])
    assert_equal 1_000_001, sparse.length
    assert_equal "far", sparse[1_000_000]
    typed = Devalue.parse(by_name["typed"])
    assert_same typed[0].buffer, typed[1].buffer
    vectors = Devalue.parse(by_name["vector"], REVIVERS)
    assert_equal Vector.new(1, 2), vectors[0]
    assert_same Devalue::UNDEFINED, Devalue.parse(by_name["undefined-root"])
  end

  def random_value(rnd, depth, pool)
    return pool.sample(random: rnd) if !pool.empty? && rnd.rand < 0.08

    if depth <= 0 || rnd.rand < 0.45
      case rnd.rand(15)
      when 0 then rnd.rand(-1000..999)
      when 1 then (rnd.rand - 0.5) * (10.0**rnd.rand(-20..19))
      when 2 then [Float::NAN, Float::INFINITY, -Float::INFINITY, -0.0, 0.0, (2**53) - 1, 1e21, 5e-324].sample(random: rnd)
      when 3 then STRINGS.sample(random: rnd)
      when 4 then Devalue::UNDEFINED
      when 5 then nil
      when 6 then rnd.rand < 0.5
      when 7 then [Devalue::BigInt.new(rnd.rand(10**6)), (2**64) + rnd.rand(100), -(2**70)].sample(random: rnd)
      when 8 then Time.at(Time.utc(1000).to_r + Rational(rnd.rand(2 * (10**14)), 1000)).utc
      when 9 then [Devalue::JSRegExp.new("a.b", "g"), Devalue::JSRegExp.new("x\\/y", "i")].sample(random: rnd)
      when 10 then [Devalue::URL.new("https://example.com/a%20b?x=1#f"), Devalue::URLSearchParams.new("a=1&b=2")].sample(random: rnd)
      when 11
        buffer = Devalue::ArrayBuffer.new((0...16).to_a.pack("C*"))
        [Devalue::TypedArray.of("Float64Array", [0.1, Float::NAN]), Devalue::TypedArray.new("Uint8Array", buffer, 4, 4),
         Devalue::TypedArray.new("DataView", buffer), buffer][rnd.rand(4)]
      when 12 then Devalue::Boxed.new([5, "s", true, Devalue::BigInt.new(7), Float::NAN].sample(random: rnd))
      when 13 then Vector.new(rnd.rand(10), STRINGS.sample(random: rnd))
      else KEYS.sample(random: rnd)
      end
    else
      case rnd.rand(7)
      when 0
        list = []
        pool << list
        rnd.rand(5).times { list << (rnd.rand < 0.8 ? random_value(rnd, depth - 1, pool) : Devalue::HOLE) }
        list
      when 1
        sparse = Devalue::SparseArray.new(rnd.rand(1..59))
        pool << sparse
        sparse.items[rnd.rand(sparse.length)] = random_value(rnd, depth - 1, pool)
        sparse
      when 2, 3
        hash = rnd.rand < 0.15 ? Devalue::NullObject.new : {}
        pool << hash
        rnd.rand(4).times { hash[KEYS.sample(random: rnd)] = random_value(rnd, depth - 1, pool) }
        hash
      when 4
        set = Devalue::JSSet.new
        pool << set
        rnd.rand(4).times { set << random_value(rnd, depth - 1, pool) }
        set
      when 5
        map = Devalue::JSMap.new
        pool << map
        rnd.rand(3).times { map[random_value(rnd, depth - 1, pool)] = random_value(rnd, depth - 1, pool) }
        map
      else
        Vector.new(random_value(rnd, depth - 1, pool), random_value(rnd, depth - 1, pool))
      end
    end
  end

  def test_javascript_reads_ruby_output
    texts = Array.new(CASES) { |i| Devalue.stringify(random_value(Random.new(i), 4, []), REDUCERS) }
    js = run_js(JSON.generate(texts), "roundtrip")
    unchanged = 0
    failures = texts.zip(js).filter_map do |text, out|
      ours = rewrite(text)
      unchanged += 1 if out == text
      [text, out, ours] unless !out.nil? && out == ours
    end
    assert_empty failures.first(3), "#{failures.size} of #{texts.size} cases differ"
    assert_operator unchanged, :>=, texts.size * 0.95
  end
end
