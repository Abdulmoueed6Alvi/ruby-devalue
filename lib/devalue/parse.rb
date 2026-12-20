# frozen_string_literal: true

require "time"

module Devalue
  # A port of devalue's parse / unflatten.
  class Unflattener
    SENTINELS = { -1 => UNDEFINED, -3 => Float::NAN, -4 => Float::INFINITY, -5 => -Float::INFINITY, -6 => -0.0 }.freeze
    MAX_ARRAY_LEN = (2**32) - 1
    TYPED = (TypedArray::ELEMENTS.keys).freeze
    ISO_RE = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})\.(\d{3})Z\z/

    def initialize(values, revivers)
      @values = values
      @revivers = revivers || {}
      @hydrated = {}
      @hydrating = {}
    end

    def self.run(parsed, revivers)
      if parsed.is_a?(Numeric)
        return SENTINELS[parsed.to_i] if index?(parsed) && SENTINELS.key?(parsed.to_i)

        raise ArgumentError, "Invalid input"
      end
      raise ArgumentError, "Invalid input" unless parsed.is_a?(Array) && !parsed.empty?

      new(parsed, revivers).hydrate(0)
    end

    def self.index?(value)
      value.is_a?(Integer) || (value.is_a?(Float) && value.finite? && value == value.floor)
    end

    def hydrate(index)
      raise ArgumentError, "Invalid input" unless index.is_a?(Numeric)
      return SENTINELS[index.to_i] if self.class.index?(index) && SENTINELS.key?(index.to_i)
      return UNDEFINED if !self.class.index?(index) || index.negative?

      index = index.to_i
      return @hydrated[index] if @hydrated.key?(index)
      raise ArgumentError, "Invalid input" if index >= @values.length

      value = @values[index]
      case value
      when Hash then hydrate_object(index, value)
      when Array
        if value.first.is_a?(String) then hydrate_tagged(index, value)
        elsif value.first == -7 && value.first.is_a?(Integer) then hydrate_sparse(index, value)
        else hydrate_array(index, value)
        end
      else
        @hydrated[index] = value
      end
    end

    private

    def invalid = ArgumentError.new("Invalid input")

    def get_raw(index)
      raise invalid unless self.class.index?(index) && index >= 0 && index < @values.length

      @values[index.to_i]
    end

    def array_index?(key)
      key.match?(/\A(?:0|[1-9]\d*)\z/) && key.to_i <= (2**32) - 2
    end

    def js_keys(hash)
      indices, rest = hash.keys.partition { |k| array_index?(k) }
      indices.empty? ? hash.keys : indices.sort_by(&:to_i) + rest
    end

    def hydrate_object(index, value)
      obj = {}
      @hydrated[index] = obj
      js_keys(value).each do |key|
        raise ArgumentError, "Cannot parse an object with a `__proto__` property" if key == "__proto__"

        obj[key] = hydrate(value[key])
      end
      obj
    end

    def hydrate_array(index, value)
      array = Array.new(value.length, HOLE)
      @hydrated[index] = array
      value.each_with_index do |n, i|
        next if n == -2 && n.is_a?(Numeric)

        array[i] = hydrate(n)
      end
      array
    end

    def hydrate_sparse(index, value)
      length = value[1]
      raise invalid unless self.class.index?(length) && length >= 0 && length <= MAX_ARRAY_LEN

      sparse = SparseArray.new(length.to_i)
      @hydrated[index] = sparse
      (2...value.length).step(2) do |j|
        idx = value[j]
        raise invalid unless self.class.index?(idx) && idx >= 0 && idx < length

        sparse.items[idx.to_i] = hydrate(value.fetch(j + 1, -1))
      end
      sparse
    end

    def hydrate_tagged(index, value)
      kind = value[0]
      reviver = @revivers[kind] || @revivers[kind.to_sym]
      return revive_custom(index, value, reviver) if reviver

      arg = value.fetch(1, UNDEFINED)
      case kind
      when "Set"
        set = JSSet.new
        @hydrated[index] = set
        value.drop(1).each { |n| set << hydrate(n) }
        set
      when "Map"
        map = JSMap.new
        @hydrated[index] = map
        (1...value.length).step(2) { |j| map[hydrate(value[j])] = hydrate(value.fetch(j + 1, -1)) }
        map
      when "null"
        obj = NullObject.new
        @hydrated[index] = obj
        (1...value.length).step(2) do |j|
          key = value[j]
          raise ArgumentError, "Cannot parse an object with a non-string key" unless key.is_a?(String)
          raise ArgumentError, "Cannot parse an object with a `__proto__` property" if key == "__proto__"

          obj[key] = hydrate(value.fetch(j + 1, -1))
        end
        obj
      else
        @hydrated[index] = revive_builtin(kind, value, arg)
      end
    end

    def revive_custom(index, value, reviver)
      i = value.fetch(1, nil)
      unless i.is_a?(Numeric)
        @values << i
        i = @values.length - 1
      end
      return @hydrated[index] = reviver.call(@hydrated[i.to_i]) if self.class.index?(i) && @hydrated.key?(i.to_i)

      slot = self.class.index?(i) ? i.to_i : -1
      raise ArgumentError, "Invalid circular reference" if @hydrating.key?(slot)

      @hydrating[slot] = true
      result = reviver.call(hydrate(i))
      @hydrating.delete(slot)
      @hydrated[index] = result
    end

    def revive_builtin(kind, value, arg)
      case kind
      when "Date" then parse_date(arg)
      when "RegExp"
        flags = value.fetch(2, "")
        JSRegExp.new(arg.to_s, flags.is_a?(Undefined) ? "" : flags.to_s)
      when "Object"
        boxable = self.class.index?(arg) && [-3, -4, -5, -6].include?(arg.to_i)
        unless boxable
          wrapped = get_raw(arg)
          is_bigint = wrapped.is_a?(Array) && wrapped.first == "BigInt"
          raise invalid if (wrapped.nil? || wrapped.is_a?(Array) || wrapped.is_a?(Hash)) && !is_bigint
        end
        Boxed.new(hydrate(arg))
      when "BigInt" then bigint(arg)
      when *TYPED then revive_view(kind, value, arg)
      when "ArrayBuffer"
        raise ArgumentError, "Invalid ArrayBuffer encoding" unless arg.is_a?(String)

        ArrayBuffer.new(arg.unpack1("m"))
      when "URL" then URL.new(arg.to_s)
      when "URLSearchParams" then URLSearchParams.new(arg.to_s)
      else
        raise ArgumentError, "Unknown type #{kind}" unless Temporal::KINDS.include?(kind)

        Temporal.new(kind, arg.to_s)
      end
    end

    def revive_view(kind, value, arg)
      raw = get_raw(arg)
      raise invalid unless raw.is_a?(Array) && raw.first == "ArrayBuffer"

      buffer = hydrate(arg)
      raise invalid unless buffer.is_a?(ArrayBuffer)

      if value.length > 2
        TypedArray.new(kind, buffer, value[2].to_i, value[3]&.to_i)
      else
        TypedArray.new(kind, buffer)
      end
    end

    def bigint(arg)
      text = arg.is_a?(String) ? arg.strip : arg
      return BigInt.new(0) if text == ""
      return BigInt.new(Integer(text)) if text.is_a?(String)
      return BigInt.new(text.to_i) if self.class.index?(text) || (text.is_a?(Numeric) && text == text.to_i)

      raise ArgumentError, "Cannot convert #{arg.inspect} to a BigInt"
    rescue ArgumentError, TypeError
      raise ArgumentError, "Cannot convert #{arg.inspect} to a BigInt"
    end

    # new Date(text): a UTC Time, or a JSDate when the text is not a usable date.
    def parse_date(text)
      return JSDate.new(text.nil? ? "" : text.to_s) unless text.is_a?(String)

      if (m = ISO_RE.match(text))
        year, month, day, hour, min, sec, ms = m.captures.map(&:to_i)
        if month.between?(1, 12) && day.between?(1, Date.new(year, month, -1).day) && hour <= 23 && min <= 59 && sec <= 59
          return Time.utc(year, month, day, hour, min, Rational((sec * 1000) + ms, 1000))
        end
      end
      Time.iso8601(text).utc
    rescue ArgumentError, Date::Error
      JSDate.new(text)
    end
  end
end
