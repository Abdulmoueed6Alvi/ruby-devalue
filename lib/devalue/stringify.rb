# frozen_string_literal: true

require "date"
require "set"
require "time"
require "uri"

module Devalue
  # Raised for values devalue cannot write. #path says where the value sits
  # (such as ".users[0].avatar"), #value is the value itself.
  class Error < StandardError
    attr_reader :path, :value, :root

    def initialize(message, path, value, root)
      super(message)
      @path = path
      @value = value
      @root = root
    end
  end

  # A port of devalue's stringify.
  class Stringifier
    UNDEFINED_INDEX = -1
    HOLE_INDEX = -2
    NAN_INDEX = -3
    POSITIVE_INFINITY_INDEX = -4
    NEGATIVE_INFINITY_INDEX = -5
    NEGATIVE_ZERO_INDEX = -6
    SPARSE_INDEX = -7
    MAP_KEY = Object.new.freeze
    IDENTIFIER = /\A[a-zA-Z_$][a-zA-Z_$0-9]*\z/

    def initialize(root, reducers)
      @root = root
      @reducers = reducers.to_a
      @stringified = []
      @indexes = {}
      @keep = []
      @keys = []
    end

    def run
      index = flatten(@root)
      index.negative? ? index.to_s : "[#{@stringified.join(',')}]"
    end

    private

    def q(str) = JSONText.devalue_string(str)

    def error(message, thing)
      parts = []
      i = 0
      while i < @keys.length
        segment = @keys[i]
        if segment.equal?(MAP_KEY)
          i += 1
          key = @keys[i]
          primitive = key.nil? || key.is_a?(String) || key.is_a?(Numeric) || [true, false].include?(key)
          parts << ".get(#{primitive ? primitive_text(key) : '...'})"
        elsif segment.is_a?(Integer)
          parts << "[#{segment}]"
        elsif segment.match?(IDENTIFIER)
          parts << ".#{segment}"
        else
          parts << "[#{q(segment)}]"
        end
        i += 1
      end
      Error.new(message, parts.join, thing, @root)
    end

    def identity(value)
      case value
      when nil then [:null]
      when true, false then [:b, value]
      when BigInt then [:big, value.value]
      when Integer then value.abs <= MAX_SAFE_INTEGER ? [:n, value.to_f] : [:big, value]
      when Float then [:n, value]
      when URL, URLSearchParams, JSDate then [:id, value.object_id]
      when String then [:s, value]
      when Symbol then [:s, value.to_s]
      else [:id, value.object_id]
      end
    end

    def js_truthy?(value)
      case value
      when nil, false, Undefined then false
      when Integer, Float then !(value.zero? || (value.is_a?(Float) && value.nan?))
      when String then !value.empty?
      else true
      end
    end

    def flatten(thing)
      return UNDEFINED_INDEX if thing.is_a?(Undefined)

      if thing.is_a?(Float)
        return NAN_INDEX if thing.nan?
        return POSITIVE_INFINITY_INDEX if thing == Float::INFINITY
        return NEGATIVE_INFINITY_INDEX if thing == -Float::INFINITY
        return NEGATIVE_ZERO_INDEX if thing.zero? && (1.0 / thing).negative?
      end
      ident = identity(thing)
      return @indexes[ident] if @indexes.key?(ident)

      index = @stringified.length
      @stringified << ""
      @indexes[ident] = index
      @keep << thing

      @reducers.each do |key, fn|
        reduced = fn.call(thing)
        if js_truthy?(reduced)
          @stringified[index] = "[#{q(key.to_s)},#{flatten(reduced)}]"
          return index
        end
      end

      @stringified[index] = write(thing)
      index
    end

    def primitive_text(thing)
      case thing
      when nil then "null"
      when true then "true"
      when false then "false"
      when String then q(thing)
      when Symbol then q(thing.to_s)
      when BigInt then %(["BigInt","#{thing.value}"])
      when Integer then thing.abs <= MAX_SAFE_INTEGER ? thing.to_s : %(["BigInt","#{thing}"])
      when Float then thing.zero? && (1.0 / thing).negative? ? NEGATIVE_ZERO_INDEX.to_s : JSONText.js_number(thing)
      end
    end

    def iso(value)
      time =
        case value
        when Time then value
        when DateTime then value.to_time
        else Time.utc(value.year, value.month, value.day)
        end.utc
      year = time.year
      head = year.between?(0, 9999) ? format("%04d", year) : format("%+07d", year)
      head + time.strftime("-%m-%dT%H:%M:%S") + format(".%03dZ", time.usec / 1000)
    end

    def write(thing)
      case thing
      when nil, true, false, Integer, Float, BigInt, Symbol then primitive_text(thing)
      when JSDate then %(["Date",#{q(thing.to_s)}])
      when URL then %(["URL",#{q(thing.to_s)}])
      when URLSearchParams then %(["URLSearchParams",#{q(thing.to_s)}])
      when String then primitive_text(thing)
      when Boxed then %(["Object",#{flatten(thing.value)}])
      when Time, DateTime, Date then %(["Date","#{iso(thing)}"])
      when URI::Generic then %(["URL",#{q(thing.to_s)}])
      when JSRegExp, Regexp
        regexp = thing.is_a?(Regexp) ? JSRegExp.from_regexp(thing) : thing
        regexp.flags.empty? ? %(["RegExp",#{q(regexp.source)}]) : %(["RegExp",#{q(regexp.source)},"#{regexp.flags}"])
      when Temporal then %(["#{thing.kind}",#{q(thing.text)}])
      when JSSet, Set then %(["Set"#{thing.map { |item| ",#{flatten(item)}" }.join}])
      when JSMap then write_map(thing.entries)
      when ArrayBuffer then %(["ArrayBuffer","#{[thing.data].pack("m0")}"])
      when TypedArray then write_view(thing)
      when Array, SparseArray then write_array(thing)
      when Hash
        if thing.each_key.all? { |k| k.is_a?(String) || k.is_a?(Symbol) }
          write_object(thing)
        else
          write_map(thing.to_a)
        end
      when Struct then write_object(thing.to_h)
      when Proc, Method then raise error("Cannot stringify a function", thing)
      else
        return write_object(thing.to_h) if defined?(Data) && thing.is_a?(Data)

        raise error("Cannot stringify arbitrary non-POJOs", thing)
      end
    end

    def write_map(pairs)
      out = +'["Map"'
      pairs.each do |k, v|
        @keys.push(MAP_KEY, k)
        out << ",#{flatten(k)},#{flatten(v)}"
        @keys.pop(2)
      end
      out << "]"
    end

    def write_view(view)
      out = +%(["#{view.kind}",#{flatten(view.buffer)})
      out << ",#{view.byte_offset},#{view.length}" if view.byte_length != view.buffer.bytesize
      out << "]"
    end

    def array_index?(key)
      return false unless key.match?(/\A(?:0|[1-9]\d*)\z/)

      key.to_i <= (2**32) - 2
    end

    def js_key_order(keys)
      indices, rest = keys.partition { |k| array_index?(k) }
      return keys if indices.empty?

      indices.sort_by(&:to_i) + rest
    end

    def write_object(hash)
      by_key = hash.to_h { |k, v| [k.to_s, v] }
      items = js_key_order(by_key.keys).map { |k| [k, by_key[k]] }
      if hash.is_a?(NullObject)
        out = +'["null"'
        items.each do |k, v|
          raise error("Cannot stringify objects with __proto__ keys", hash) if k == "__proto__"

          @keys << k
          out << ",#{q(k)},#{flatten(v)}"
          @keys.pop
        end
        return out << "]"
      end
      parts = items.map do |k, v|
        raise error("Cannot stringify objects with __proto__ keys", hash) if k == "__proto__"

        @keys << k
        part = "#{q(k)}:#{flatten(v)}"
        @keys.pop
        part
      end
      "{#{parts.join(',')}}"
    end

    def write_array(thing)
      if thing.is_a?(SparseArray)
        length = thing.length
        has = ->(i) { thing.items.key?(i) }
        get = ->(i) { thing.items[i] }
        populated = -> { thing.items.keys.sort }
      else
        length = thing.length
        has = ->(i) { !thing[i].is_a?(Hole) }
        get = ->(i) { thing[i] }
        populated = -> { (0...length).reject { |i| thing[i].is_a?(Hole) } }
      end
      parts = []
      mostly_dense = false
      i = 0
      while i < length
        if has.call(i)
          @keys << i
          parts << flatten(get.call(i)).to_s
          @keys.pop
        elsif mostly_dense
          parts << HOLE_INDEX.to_s
        else
          filled = populated.call
          digits = length.to_s.length
          hole_cost = (length - filled.length) * 3
          sparse_cost = 4 + digits + (filled.length * (digits + 1))
          if hole_cost > sparse_cost
            out = +"[#{SPARSE_INDEX},#{length}"
            filled.each do |key|
              @keys << key
              out << ",#{key},#{flatten(get.call(key))}"
              @keys.pop
            end
            return out << "]"
          end
          mostly_dense = true
          parts << HOLE_INDEX.to_s
        end
        i += 1
      end
      "[#{parts.join(',')}]"
    end
  end
end
