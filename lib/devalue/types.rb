# frozen_string_literal: true

module Devalue
  MAX_SAFE_INTEGER = (2**53) - 1

  # JavaScript's +undefined+. Use the Devalue::UNDEFINED constant; +nil+ stands for +null+.
  class Undefined
    def inspect = "UNDEFINED"
    def to_s = "undefined"
  end

  # An empty slot in a JavaScript array ([1, , 3]). Use the Devalue::HOLE constant.
  class Hole
    def inspect = "HOLE"
    def to_s = "hole"
  end

  UNDEFINED = Undefined.new.freeze
  HOLE = Hole.new.freeze

  # An integer that is always sent as a JavaScript +bigint+. Plain Integers
  # beyond JavaScript's safe range (about 9e15) are sent as bigints too.
  # Bigints read from a payload come back as BigInt, so a round trip keeps
  # them; use #to_i for a plain Integer. Arithmetic works and gives Integers.
  class BigInt < Numeric
    attr_reader :value

    def initialize(value)
      super()
      @value = Integer(value)
    end

    def to_i = @value
    alias to_int to_i
    def to_s(*args) = @value.to_s(*args)
    def inspect = "BigInt(#{@value})"
    def hash = [BigInt, @value].hash
    def eql?(other) = other.is_a?(BigInt) && other.value == @value

    def ==(other)
      other = other.value if other.is_a?(BigInt)
      @value == other
    end

    def <=>(other)
      other = other.value if other.is_a?(BigInt)
      @value <=> other
    end

    def coerce(other) = [other, @value]

    %i[+ - * / % ** & | ^ << >> -@ abs].each do |op|
      define_method(op) do |*args|
        args = args.map { |a| a.is_a?(BigInt) ? a.value : a }
        @value.public_send(op, *args)
      end
    end
  end

  # A String that is sent as a JavaScript URL object.
  class URL < String
    def inspect = "#<Devalue::URL #{super}>"
  end

  # A JavaScript regular expression: its source and flags.
  class JSRegExp
    attr_reader :source, :flags

    def initialize(source, flags = "")
      @source = source
      @flags = flags
    end

    # Reads a /source/flags literal, as String(regexp) writes it.
    def self.parse(literal)
      last = literal.rindex("/") || 0
      new(literal[1...last].to_s, literal[(last + 1)..].to_s)
    end

    # Writes a Ruby Regexp as JavaScript would: slashes escaped; IGNORECASE
    # becomes i and MULTILINE (dot matches newline) becomes s.
    def self.from_regexp(regexp)
      flags = +""
      flags << "i" if regexp.options & Regexp::IGNORECASE != 0
      flags << "s" if regexp.options & Regexp::MULTILINE != 0
      source = escape_slashes(regexp.source)
      new(source.empty? ? "(?:)" : source, flags)
    end

    def self.escape_slashes(source)
      out = +""
      escaped = false
      in_class = false
      source.each_char do |ch|
        if escaped
          escaped = false
        elsif ch == "\\"
          escaped = true
        elsif ch == "["
          in_class = true
        elsif ch == "]"
          in_class = false
        elsif ch == "/" && !in_class
          out << "\\"
        end
        out << ch
      end
      out
    end

    # Compiles it as a Ruby Regexp (best effort: i and s carry over, the
    # syntax is not translated).
    def to_regexp
      options = 0
      options |= Regexp::IGNORECASE if flags.include?("i")
      options |= Regexp::MULTILINE if flags.include?("s")
      Regexp.new(source == "(?:)" ? "" : source, options)
    end

    def to_s = "/#{source}/#{flags}"
    def inspect = "#<Devalue::JSRegExp #{self}>"
    def ==(other) = other.is_a?(JSRegExp) && other.source == source && other.flags == flags
    alias eql? ==
    def hash = [source, flags].hash
  end

  # A String (the query string) that is sent as URLSearchParams.
  class URLSearchParams < String
    def inspect = "#<Devalue::URLSearchParams #{super}>"
  end

  # A JavaScript date Ruby's Time should not stand for: an invalid date ("")
  # or one out of JavaScript's range. It keeps the ISO text as sent.
  class JSDate < String
    def inspect = "#<Devalue::JSDate #{super}>"
  end

  # A boxed primitive, such as new Number(5) or Object(1n).
  class Boxed
    attr_reader :value

    def initialize(value)
      @value = value
    end

    def ==(other) = other.is_a?(Boxed) && other.value == value
    def inspect = "#<Devalue::Boxed #{value.inspect}>"
  end

  # A Hash that stands for an object made with Object.create(null).
  class NullObject < Hash
  end

  # A Temporal value (Temporal.PlainDate and so on), kept as its kind and text.
  class Temporal
    KINDS = %w[Temporal.Duration Temporal.Instant Temporal.PlainDate Temporal.PlainTime Temporal.PlainDateTime
               Temporal.PlainMonthDay Temporal.PlainYearMonth Temporal.ZonedDateTime].freeze

    attr_reader :kind, :text

    def initialize(kind, text)
      raise ArgumentError, "unknown Temporal kind: #{kind.inspect}" unless KINDS.include?(kind)

      @kind = kind
      @text = text
    end

    def ==(other) = other.is_a?(Temporal) && other.kind == kind && other.text == text
    def inspect = "#<Devalue::Temporal #{kind} #{text}>"
  end

  # A JavaScript array with a length and only some slots filled. devalue
  # sends very sparse arrays this way; #items maps filled indices to values.
  class SparseArray
    attr_accessor :length
    attr_reader :items

    def initialize(length, items = {})
      @length = length
      @items = items.dup
    end

    def [](index) = @items.fetch(index, HOLE)

    def []=(index, value)
      @length = index + 1 if index >= @length
      @items[index] = value
    end

    def to_a = Array.new(@length) { |i| @items.fetch(i, HOLE) }
    def ==(other) = other.is_a?(SparseArray) && other.length == length && other.items == items
    def inspect = "#<Devalue::SparseArray length=#{length} #{items.inspect}>"
  end

  # A JavaScript ArrayBuffer: bytes that typed arrays can share.
  class ArrayBuffer
    attr_reader :data

    def initialize(data = "")
      @data = data.b
    end

    def bytesize = @data.bytesize
    def ==(other) = other.is_a?(ArrayBuffer) && other.data == data
    def inspect = "#<Devalue::ArrayBuffer #{data.inspect}>"
  end

  # A typed array (or DataView): a view of +length+ elements of an
  # ArrayBuffer, starting at +byte_offset+. TypedArray.of("Float32Array",
  # [1.5]) makes one with its own buffer; #to_a reads the numbers
  # (little-endian), #bytes the bytes it covers.
  class TypedArray
    ELEMENTS = {
      "Int8Array" => [1, "c"], "Uint8Array" => [1, "C"], "Uint8ClampedArray" => [1, "C"],
      "Int16Array" => [2, "s<"], "Uint16Array" => [2, "S<"], "Float16Array" => [2, nil],
      "Int32Array" => [4, "l<"], "Uint32Array" => [4, "L<"], "Float32Array" => [4, "e"],
      "Float64Array" => [8, "E"], "BigInt64Array" => [8, "q<"], "BigUint64Array" => [8, "Q<"],
      "DataView" => [1, "C"]
    }.freeze

    attr_reader :kind, :buffer, :byte_offset, :length

    def initialize(kind, buffer, byte_offset = 0, length = nil)
      size = ELEMENTS.fetch(kind) { raise ArgumentError, "unknown typed array kind: #{kind.inspect}" }[0]
      raise ArgumentError, "start offset of #{kind} should be a multiple of #{size}" unless (byte_offset % size).zero?

      if length.nil?
        rest = buffer.bytesize - byte_offset
        raise ArgumentError, "byte length of #{kind} should be a multiple of #{size}" unless (rest % size).zero?

        length = rest / size
      end
      if byte_offset.negative? || length.negative? || byte_offset + (length * size) > buffer.bytesize
        raise ArgumentError, "invalid #{kind} length"
      end

      @kind = kind
      @buffer = buffer
      @byte_offset = byte_offset
      @length = length
    end

    def self.of(kind, values)
      code = ELEMENTS.fetch(kind) { raise ArgumentError, "unknown typed array kind: #{kind.inspect}" }[1]
      raise ArgumentError, "#{kind} values cannot be packed" if code.nil?

      values = values.map { |v| kind.start_with?("Big") ? Integer(v) : v }
      new(kind, ArrayBuffer.new(values.pack("#{code}*")))
    end

    def byte_length = @length * ELEMENTS[@kind][0]
    def bytes = @buffer.data.byteslice(@byte_offset, byte_length)

    def to_a
      code = ELEMENTS[@kind][1]
      raise NotImplementedError, "reading Float16Array values is not supported" if code.nil?

      values = bytes.unpack("#{code}*")
      @kind.start_with?("Big") ? values.map { |v| BigInt.new(v) } : values
    end

    def ==(other) = other.is_a?(TypedArray) && other.kind == kind && other.bytes == bytes
    def inspect = "#<Devalue::TypedArray #{kind} offset=#{byte_offset} length=#{length}>"
  end

  # Gives a Hash key that compares the way JavaScript's Map and Set compare:
  # strings, numbers, booleans, nil, undefined and bigints by value (NaN
  # equals NaN, -0 equals 0); everything else by identity.
  module SameValueZero
    module_function

    def key(value)
      case value
      when String then value.is_a?(URL) ? [:id, value.object_id] : [:s, value]
      when Symbol then [:s, value.to_s]
      when true, false then [:b, value]
      when nil then [:null]
      when Undefined then [:undefined]
      when BigInt then [:big, value.value]
      when Integer
        value.abs <= MAX_SAFE_INTEGER ? [:n, value.to_f] : [:big, value]
      when Float
        return [:nan] if value.nan?

        [:n, value.zero? ? 0.0 : value]
      else
        [:id, value.object_id]
      end
    end

    def normalize(value)
      value.is_a?(Float) && value.zero? ? 0.0 : value
    end
  end

  # An ordered map with JavaScript Map semantics: keys may be any value,
  # including Hashes and Arrays. See SameValueZero for how keys match.
  class JSMap
    include Enumerable

    def initialize(pairs = nil)
      @keys = []
      @values = []
      @index = {}
      pairs&.each { |k, v| self[k] = v }
    end

    def [](key)
      i = @index[SameValueZero.key(key)]
      i && @values[i]
    end

    def fetch(key, *default)
      i = @index[SameValueZero.key(key)]
      return @values[i] if i
      return yield(key) if block_given?
      return default.first unless default.empty?

      raise KeyError, "key not found: #{key.inspect}"
    end

    def []=(key, value)
      key = SameValueZero.normalize(key)
      k = SameValueZero.key(key)
      if (i = @index[k])
        @values[i] = value
      else
        @index[k] = @keys.length
        @keys << key
        @values << value
      end
    end

    def key?(key) = @index.key?(SameValueZero.key(key))
    alias include? key?
    alias has_key? key?

    def delete(key)
      i = @index.delete(SameValueZero.key(key))
      return nil unless i

      @keys.delete_at(i)
      value = @values.delete_at(i)
      @index.transform_values! { |p| p > i ? p - 1 : p }
      value
    end

    def each(&block)
      return enum_for(:each) unless block

      @keys.zip(@values).each(&block)
      self
    end

    def each_pair(&block) = each(&block)
    def keys = @keys.dup
    def values = @values.dup
    def size = @keys.size
    alias length size
    def empty? = @keys.empty?
    def to_h = @keys.zip(@values).to_h
    def entries = @keys.zip(@values)

    def clear
      @keys.clear
      @values.clear
      @index.clear
      self
    end

    def ==(other)
      return false unless other.is_a?(JSMap) || other.is_a?(Hash)
      return false unless other.size == size

      each.all? { |k, v| other.key?(k) && other[k] == v }
    end

    def inspect = "#<Devalue::JSMap #{entries.inspect}>"

    # @api private
    def nth_key(n)
      raise IndexError, "index out of bounds" if n > @keys.size

      n < @keys.size ? @keys[n] : UNDEFINED
    end

    # @api private
    def row_value(n) = n < @values.size ? @values[n] : UNDEFINED

    # @api private
    def set_row_value(n, value)
      @values[n] = value
    end

    # @api private
    def replace_key(old_key, new_key)
      pairs = entries.map { |k, v| [k.equal?(old_key) ? new_key : k, v] }
      clear
      pairs.each { |k, v| self[k] = v }
    end
  end

  # An ordered set with JavaScript Set semantics (see JSMap).
  class JSSet
    include Enumerable

    def initialize(items = nil)
      @items = []
      @index = {}
      items&.each { |item| add(item) }
    end

    def add(value)
      value = SameValueZero.normalize(value)
      k = SameValueZero.key(value)
      unless @index.key?(k)
        @index[k] = @items.length
        @items << value
      end
      self
    end
    alias << add

    def include?(value) = @index.key?(SameValueZero.key(value))
    alias member? include?

    def delete(value)
      i = @index.delete(SameValueZero.key(value))
      return self unless i

      @items.delete_at(i)
      @index.transform_values! { |p| p > i ? p - 1 : p }
      self
    end

    def each(&block)
      return enum_for(:each) unless block

      @items.each(&block)
      self
    end

    def size = @items.size
    alias length size
    def empty? = @items.empty?
    def to_a = @items.dup
    def to_set = Set.new(@items)

    def clear
      @items.clear
      @index.clear
      self
    end

    def ==(other)
      return false unless other.is_a?(JSSet) || other.is_a?(Set)
      return false unless other.size == size

      @items.all? { |item| other.include?(item) }
    end

    def inspect = "#<Devalue::JSSet #{@items.inspect}>"

    # @api private
    def nth(n)
      raise IndexError, "index out of bounds" if n > @items.size

      n < @items.size ? @items[n] : UNDEFINED
    end

    # @api private
    def replace_at(index, value)
      items = @items.dup
      items << UNDEFINED while items.size <= index
      items[index] = value
      clear
      items.each { |item| add(item) }
    end
  end

end
