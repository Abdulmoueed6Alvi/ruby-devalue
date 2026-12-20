# frozen_string_literal: true

require_relative "test_helper"

class DevalueTest < Minitest::Test
  D = Devalue

  def roundtrip(value) = D.parse(D.stringify(value))

  def test_plain_values
    assert_equal '[{"a":1,"b":2},1,[3,4,5],true,null,"x"]', D.stringify({ a: 1, "b" => [true, nil, "x"] })
    assert_equal({ "a" => 1, "b" => [true, nil, "x"] }, D.parse('[{"a":1,"b":2},1,[3,4,5],true,null,"x"]'))
  end

  def test_repeated_primitives_share_a_slot
    assert_equal '[[1,1,2,2],"x",1]', D.stringify(["x", "x", 1, 1.0])
  end

  def test_root_sentinels
    assert_equal "-1", D.stringify(D::UNDEFINED)
    assert_equal "-3", D.stringify(Float::NAN)
    assert_equal "-6", D.stringify(-0.0)
    assert_same D::UNDEFINED, D.parse("-1")
    assert_equal Float::INFINITY, D.parse("-4")
    assert_raises(ArgumentError) { D.parse("1") }
  end

  def test_dates
    time = Time.utc(2026, 12, 20, 6, 30, Rational(15_123_456, 1_000_000))
    text = D.stringify(time)
    assert_equal '[["Date","2026-12-20T06:30:15.123Z"]]', text
    assert_equal Time.utc(2026, 12, 20, 6, 30, Rational(15_123, 1000)), D.parse(text)
    assert_equal '[["Date","0999-02-03T00:00:00.000Z"]]', D.stringify(Date.new(999, 2, 3))
    assert_equal D::JSDate.new(""), D.parse('[["Date",""]]')
    assert_equal '[["Date",""]]', D.stringify(D::JSDate.new(""))
  end

  def test_bigints
    text = D.stringify([D::BigInt.new(5), 2**70, 5])
    assert_equal '[[1,2,3],["BigInt","5"],["BigInt","1180591620717411303424"],5]', text
    back = D.parse(text)
    assert_equal [5, 2**70, 5], back
    assert_kind_of D::BigInt, back[0]
  end

  def test_sets_maps_and_identity
    map = D::JSMap.new([[{ "id" => 1 }, "first"], [{ "id" => 1 }, "second"]])
    assert_equal 2, roundtrip(map).size
    assert_equal '[["Map",1,2],1,"one"]', D.stringify({ 1 => "one" })
    set = roundtrip(Set["b", "a"])
    assert_kind_of D::JSSet, set
    assert_equal %w[b a], set.to_a
  end

  def test_shared_and_cyclic
    shared = { "z" => 1 }
    back = roundtrip([shared, { "y" => shared }, shared])
    assert_same back[0], back[2]
    assert_same back[0], back[1]["y"]
    node = { "name" => "n" }
    node["self"] = node
    cyclic = roundtrip(node)
    assert_same cyclic, cyclic["self"]
  end

  def test_holes_and_sparse_arrays
    assert_equal "[[1,-2,2],1,3]", D.stringify([1, D::HOLE, 3])
    assert_equal [1, D::HOLE, 3], D.parse("[[1,-2,2],1,3]")
    sparse = D::SparseArray.new(1000, { 999 => "end" })
    text = D.stringify(sparse)
    assert_equal '[[-7,1000,999,1],"end"]', text
    assert_equal sparse, D.parse(text)
    assert_equal '[[-7,21,20,1],"x"]', D.stringify(([D::HOLE] * 20) + ["x"])
    huge = D.parse("[[-7,4294967295,0,1],1]")
    assert_equal 4_294_967_295, huge.length
  end

  def test_strings_are_safe_in_html
    text = D.stringify("</script><script>alert(1)</script>\u2028")
    refute_includes text, "<"
    assert_equal "</script><script>alert(1)</script>\u2028", D.parse(text)
  end

  def test_regexps_urls_boxed_null_objects
    null_obj = D::NullObject.new
    null_obj["a"] = 1
    text = D.stringify([D::JSRegExp.new("a/b", "gi"), /x/i, URI("http://x/"), D::Boxed.new(5), null_obj])
    assert_equal '[[1,2,3,4,6],["RegExp","a/b","gi"],["RegExp","x","i"],["URL","http://x/"],' \
                 '["Object",5],5,["null","a",7],1]', text
    back = D.parse(text)
    assert_equal D::JSRegExp.new("a/b", "gi"), back[0]
    assert_kind_of D::URL, back[2]
    assert_equal D::Boxed.new(5), back[3]
    assert_kind_of D::NullObject, back[4]
  end

  def test_typed_arrays
    text = D.stringify([D::TypedArray.of("Uint8Array", [1, 2]), D::TypedArray.of("Float32Array", [1.5])])
    assert_equal '[[1,3],["Uint8Array",2],["ArrayBuffer","AQI="],["Float32Array",4],["ArrayBuffer","AADAPw=="]]', text
    back = D.parse(text)
    assert_equal [1, 2], back[0].to_a
    assert_equal [1.5], back[1].to_a
    buffer = D::ArrayBuffer.new("\0" * 8)
    shared = roundtrip([D::TypedArray.new("Uint8Array", buffer, 2, 4), D::TypedArray.new("Float64Array", buffer)])
    assert_same shared[0].buffer, shared[1].buffer
    assert_raises(ArgumentError) { D::TypedArray.new("Float64Array", D::ArrayBuffer.new("abc")) }
  end

  Vector = Struct.new(:x, :y)

  def test_reducers_and_revivers
    text = D.stringify(Vector.new(1, 2), { "Vector" => ->(v) { v.is_a?(Vector) && [v.x, v.y] } })
    assert_equal '[["Vector",1],[2,3],1,2]', text
    assert_equal Vector.new(1, 2), D.parse(text, { "Vector" => ->(xy) { Vector.new(*xy) } })
    assert_raises(ArgumentError) { D.parse('[["Custom",0]]', { "Custom" => ->(v) { v } }) }
  end

  def test_unregistered_structs_are_plain_objects
    assert_equal '[{"x":1,"y":2},3,4]', D.stringify(Vector.new(3, 4))
  end

  def test_errors
    error = assert_raises(D::Error) { D.stringify({ "a" => [Object.new] }) }
    assert_equal ".a[0]", error.path
    assert_raises(D::Error) { D.stringify(-> {}) }
    assert_raises(D::Error) { D.stringify({ "__proto__" => 1 }) }
    ["[]", "{}", '[{"a":"x"}]', '[["Nope"]]', '[{"__proto__":0}]'].each do |bad|
      assert_raises(ArgumentError) { D.parse(bad) }
    end
    assert_raises(D::ParseError) { D.parse("[1,") }
  end

  def test_key_order_matches_javascript
    assert_equal '[{"2":1,"10":2,"b":3},3,2,1]', D.stringify({ "b" => 1, "10" => 2, "2" => 3 })
  end
end
