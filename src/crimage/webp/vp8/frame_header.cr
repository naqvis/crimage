module CrImage::WEBP::VP8
  # VP8 frame header decoding (RFC 6386 §9).
  #
  # A WebP lossy image contains a single keyframe. The 10-byte uncompressed
  # chunk is followed by the first boolean-coded partition holding the
  # segmentation, loop filter, partition sizes, quantization and entropy
  # probability updates.
  class FrameHeader
    record Dimensions, width : Int32, height : Int32,
      horiz_scale : Int32, vert_scale : Int32

    record Segmentation,
      enabled : Bool,
      update_map : Bool,
      update_data : Bool,
      absolute : Bool,
      tree_probs : Array(UInt8),
      quant_deltas : Array(Int32),
      loop_filter_levels : Array(Int32)

    record LoopFilter,
      use_simple : Bool,
      level : Int32,
      sharpness : Int32,
      delta_enabled : Bool,
      ref_delta : Array(Int32),
      mode_delta : Array(Int32)

    record Quantization,
      q_index : Int32,
      delta_update : Bool,
      y1_dc_delta : Int32,
      y2_dc_delta : Int32,
      y2_ac_delta : Int32,
      uv_dc_delta : Int32,
      uv_ac_delta : Int32

    record Partitions,
      count : Int32,
      sizes : Array(Int32)

    property width : Int32
    property height : Int32
    property horiz_scale : Int32
    property vert_scale : Int32
    property version : Int32
    property part0_size : Int32
    property segmentation : Segmentation
    property loop_filter : LoopFilter
    property quantization : Quantization
    property partitions : Partitions
    property coeff_probs : Array(UInt8)
    property coeff_skip_enabled : Bool
    property coeff_skip_prob : UInt8

    def initialize
      @width = 0
      @height = 0
      @horiz_scale = 0
      @vert_scale = 0
      @version = 0
      @part0_size = 0
      @segmentation = Segmentation.new(false, false, false, false,
        Array(UInt8).new(3, 255_u8),
        Array(Int32).new(4, 0),
        Array(Int32).new(4, 0))
      @loop_filter = LoopFilter.new(false, 0, 0, false,
        Array(Int32).new(4, 0),
        Array(Int32).new(4, 0))
      @quantization = Quantization.new(0, false, 0, 0, 0, 0, 0)
      @partitions = Partitions.new(1, [0])
      @coeff_probs = DEFAULT_COEFF_PROBS.dup
      @coeff_skip_enabled = false
      @coeff_skip_prob = 0_u8
    end

    # Reads only the uncompressed dimensions (used by decode_config).
    def self.read_dimensions(io : IO) : Dimensions
      header = Bytes.new(10)
      io.read_fully(header)

      tag = header[0].to_u32 |
            (header[1].to_u32 << 8) |
            (header[2].to_u32 << 16)
      raise FormatError.new("Invalid VP8 frame: not a keyframe") if (tag & 1) != 0
      raise FormatError.new("Invalid VP8 keyframe sync code") unless header[3] == 0x9d && header[4] == 0x01 && header[5] == 0x2a

      raw_w = header[6].to_u32 | (header[7].to_u32 << 8)
      raw_h = header[8].to_u32 | (header[9].to_u32 << 8)
      width = (raw_w & 0x3fff).to_i32
      height = (raw_h & 0x3fff).to_i32
      horiz_scale = (raw_w >> 14).to_i32
      vert_scale = (raw_h >> 14).to_i32

      raise FormatError.new("Invalid VP8 frame dimensions") if width == 0 || height == 0

      Dimensions.new(width, height, horiz_scale.to_i32, vert_scale.to_i32)
    end

    # Decodes the complete keyframe header from a VP8 chunk.
    #
    # `chunk_size` is the total number of bytes in the VP8 chunk; it is used
    # to validate partition bounds. Returns the boolean decoder for the
    # remainder of partition 0 (macroblock mode data).
    def decode(io : IO, chunk_size : Int32,
               guard : DecompressionGuard::Guard? = nil) : {BoolDecoder, Array(BoolDecoder)}
      uncompressed = Bytes.new(10)
      io.read_fully(uncompressed)

      tag = uncompressed[0].to_u32 |
            (uncompressed[1].to_u32 << 8) |
            (uncompressed[2].to_u32 << 16)
      raise FormatError.new("Invalid VP8 frame: not a keyframe") if (tag & 1) != 0

      @version = (tag >> 1).to_i32 & 0x03
      raise FormatError.new("Invalid VP8 frame: experimental bitstream") if ((tag >> 3) & 1) != 0
      @part0_size = (tag >> 5).to_i32

      raise FormatError.new("Invalid VP8 keyframe sync code") unless uncompressed[3] == 0x9d &&
                                                                     uncompressed[4] == 0x01 &&
                                                                     uncompressed[5] == 0x2a

      raw_w = uncompressed[6].to_u32 | (uncompressed[7].to_u32 << 8)
      raw_h = uncompressed[8].to_u32 | (uncompressed[9].to_u32 << 8)
      @width = (raw_w & 0x3fff).to_i32
      @height = (raw_h & 0x3fff).to_i32
      @horiz_scale = (raw_w >> 14).to_i32
      @vert_scale = (raw_h >> 14).to_i32

      raise FormatError.new("Invalid VP8 frame dimensions") if @width == 0 || @height == 0
      CrImage::InputValidation.validate_image_dimensions(@width, @height, "VP8")
      guard.try(&.validate_expected_size(@width, @height, 4))
      raise FormatError.new("Invalid VP8 frame: scale factors must be zero") unless @horiz_scale == 0 && @vert_scale == 0

      remaining = chunk_size - 10
      raise FormatError.new("Invalid VP8 frame: truncated first partition") if @part0_size < 2 || @part0_size > remaining

      part0 = Bytes.new(@part0_size)
      io.read_fully(part0)

      token_area_size = remaining - @part0_size
      token_area = Bytes.new(token_area_size)
      io.read_fully(token_area) if token_area_size > 0

      header_reader = BoolDecoder.new(part0)
      # 2 bits reserved (color space / clamping), must be zero for keyframes.
      raise FormatError.new("Invalid VP8 frame: reserved bits set") unless header_reader.read_uint(2) == 0

      @segmentation = decode_segmentation(header_reader)
      @loop_filter = decode_loop_filter(header_reader)
      @partitions = decode_partitions(header_reader, token_area)

      @quantization = decode_quantization(header_reader)
      # Keyframe reference header: only refresh_entropy_probs is coded
      # (RFC 6386 Annex A; refresh_last is interframe-only).
      header_reader.read_bool(128_u8)

      @coeff_probs = DEFAULT_COEFF_PROBS.dup
      decode_entropy_updates(header_reader)

      token_readers = Array(BoolDecoder).new(@partitions.count)
      offset = 0
      @partitions.sizes.each do |size|
        token_readers << BoolDecoder.new(token_area[offset, size])
        offset += size
      end

      {header_reader, token_readers}
    end

    # Dequantization factors for each segment and block type:
    # [segment][type * 2 + (dc ? 0 : 1)], where types are Y1=0, Y2=1, UV=2.
    def dequant_factors : Array(Array(Int32))
      q = @quantization
      segment_count = @segmentation.enabled ? MAX_SEGMENTS : 1
      Array(Array(Int32)).new(segment_count) do |segment|
        base_q = if @segmentation.enabled
                   @segmentation.absolute ? @segmentation.quant_deltas[segment] : q.q_index + @segmentation.quant_deltas[segment]
                 else
                   q.q_index
                 end
        factors = Array(Int32).new(6, 0)
        factors[0] = dc_q(base_q + q.y1_dc_delta)
        factors[1] = ac_q(base_q)
        factors[2] = dc_q(base_q + q.y2_dc_delta) * 2
        y2_ac = ac_q(base_q + q.y2_ac_delta) * 155 // 100
        factors[3] = y2_ac < 8 ? 8 : y2_ac
        uv_dc = dc_q(base_q + q.uv_dc_delta)
        factors[4] = uv_dc > 132 ? 132 : uv_dc
        factors[5] = ac_q(base_q + q.uv_ac_delta)
        factors
      end
    end

    private def dc_q(index : Int32) : Int32
      DC_Q_LOOKUP[index.clamp(0, 127)].to_i32
    end

    private def ac_q(index : Int32) : Int32
      AC_Q_LOOKUP[index.clamp(0, 127)].to_i32
    end

    private def decode_segmentation(reader : BoolDecoder) : Segmentation
      enabled = reader.read_bool(128_u8)
      return Segmentation.new(false, false, false, false,
        Array(UInt8).new(3, 255_u8),
        Array(Int32).new(4, 0),
        Array(Int32).new(4, 0)) unless enabled

      update_map = reader.read_bool(128_u8)
      update_data = reader.read_bool(128_u8)
      absolute = false
      quant_deltas = Array(Int32).new(4, 0)
      loop_filter_levels = Array(Int32).new(4, 0)
      tree_probs = Array(UInt8).new(3, 255_u8)

      if update_data
        absolute = reader.read_bool(128_u8)
        4.times { |i| quant_deltas[i] = reader.read_maybe_int(7) }
        4.times { |i| loop_filter_levels[i] = reader.read_maybe_int(6) }
      end

      if update_map
        3.times do |i|
          tree_probs[i] = reader.read_bool(128_u8) ? reader.read_uint(8).to_u8 : 255_u8
        end
      end

      Segmentation.new(true, update_map, update_data, absolute,
        tree_probs, quant_deltas, loop_filter_levels)
    end

    private def decode_loop_filter(reader : BoolDecoder) : LoopFilter
      use_simple = reader.read_bool(128_u8)
      level = reader.read_uint(6)
      sharpness = reader.read_uint(3)
      delta_enabled = reader.read_bool(128_u8)
      ref_delta = Array(Int32).new(4, 0)
      mode_delta = Array(Int32).new(4, 0)

      if delta_enabled && reader.read_bool(128_u8)
        4.times { |i| ref_delta[i] = reader.read_maybe_int(6) }
        4.times { |i| mode_delta[i] = reader.read_maybe_int(6) }
      end

      LoopFilter.new(use_simple, level, sharpness, delta_enabled,
        ref_delta, mode_delta)
    end

    private def decode_partitions(reader : BoolDecoder, token_area : Bytes) : Partitions
      count = 1 << reader.read_uint(2)
      size_bytes = 3 * (count - 1)
      raise FormatError.new("Invalid VP8 frame: truncated partition sizes") if token_area.size < size_bytes

      sizes = Array(Int32).new(count, 0)
      (count - 1).times do |i|
        base = i * 3
        sizes[i] = token_area[base].to_i32 |
                   (token_area[base + 1].to_i32 << 8) |
                   (token_area[base + 2].to_i32 << 16)
      end
      sizes[count - 1] = token_area.size - size_bytes
      prefix = 0
      (count - 1).times { |i| prefix += sizes[i] }
      raise FormatError.new("Invalid VP8 frame: partition size exceeds chunk") if prefix > sizes[count - 1]

      Partitions.new(count, sizes)
    end

    private def decode_quantization(reader : BoolDecoder) : Quantization
      q_index = reader.read_uint(7)
      y1_dc = reader.read_maybe_int(4)
      y2_dc = reader.read_maybe_int(4)
      y2_ac = reader.read_maybe_int(4)
      uv_dc = reader.read_maybe_int(4)
      uv_ac = reader.read_maybe_int(4)
      delta_update = y1_dc != 0 || y2_dc != 0 || y2_ac != 0 || uv_dc != 0 || uv_ac != 0

      Quantization.new(q_index, delta_update, y1_dc, y2_dc, y2_ac, uv_dc, uv_ac)
    end

    private def decode_entropy_updates(reader : BoolDecoder) : Nil
      COEFF_UPDATE_PROBS.size.times do |i|
        if reader.read_bool(COEFF_UPDATE_PROBS[i])
          @coeff_probs[i] = reader.read_uint(8).to_u8
        end
      end

      @coeff_skip_enabled = reader.read_bool(128_u8)
      @coeff_skip_prob = @coeff_skip_enabled ? reader.read_uint(8).to_u8 : 0_u8
    end
  end
end
