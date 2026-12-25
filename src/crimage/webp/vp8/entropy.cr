module CrImage::WEBP::VP8
  # Boolean entropy decoder for VP8 bitstream partitions (RFC 6386 §7).
  #
  # Unlike the VP8L bit reader, VP8 uses an MSB-first range coder where each
  # decision is driven by an 8-bit probability of the *zero* outcome. Each
  # partition has its own independent decoder instance.
  class BoolDecoder
    @data : Indexable(UInt8)
    @range : UInt32
    @value : UInt32
    @bit_count : Int32
    @pos : Int32
    @eof : Bool

    def initialize(data : Indexable(UInt8))
      @data = data
      @range = 255_u32
      @bit_count = 0
      @pos = 2
      @eof = data.size < 2

      if data.size >= 2
        @value = (data[0].to_u32 << 8) | data[1].to_u32
      else
        @value = 0_u32
        @pos = data.size
      end
    end

    # Decodes one boolean with the given probability (1..255) of a zero.
    def read_bool(prob : UInt8) : Bool
      raise FormatError.new("Unexpected EOF in VP8 bitstream") if @eof

      split = 1_u32 + ((@range - 1) * prob.to_u32 >> 8)
      split_value = split << 8

      bit : Bool
      if @value >= split_value
        bit = true
        @range -= split
        @value -= split_value
      else
        bit = false
        @range = split
      end

      while @range < 128
        @value <<= 1
        @range <<= 1
        @bit_count += 1
        if @bit_count == 8
          @bit_count = 0
          if @pos < @data.size
            @value |= @data[@pos].to_u32
            @pos += 1
          else
            @eof = true
          end
        end
      end

      bit
    end

    # Reads an unbiased n-bit unsigned integer (most significant bit first).
    def read_uint(bits : Int32) : Int32
      value = 0
      bits.times do |i|
        value |= (read_bool(128_u8) ? 1 : 0) << (bits - 1 - i)
      end
      value
    end

    # Reads a signed (zigzag-coded) n-bit integer: one sign bit then n bits.
    def read_int(bits : Int32) : Int32
      value = 0
      bits.times do |i|
        value |= (read_bool(128_u8) ? 1 : 0) << (bits - 1 - i)
      end
      read_bool(128_u8) ? -value : value
    end

    # Reads a signed integer if the leading presence flag is set.
    def read_maybe_int(bits : Int32) : Int32
      read_bool(128_u8) ? read_int(bits) : 0
    end

    # Walks a probability tree, returning the decoded symbol (the negated
    # negative leaf value in VP8's tree encoding).
    def read_tree(tree : Indexable(Int32), probs : Indexable(UInt8)) : Int32
      i = 0
      node = 0
      loop do
        node = tree[i + (read_bool(probs[i >> 1]) ? 1 : 0)]
        break if node <= 0
        i = node
      end
      -node
    end
  end
end
