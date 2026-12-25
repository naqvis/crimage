module CrImage::WEBP::VP8
  # VP8 lossy keyframe decoder (RFC 6386 §9-§15).
  #
  # Decodes the single VP8 keyframe stored in a WebP `VP8 ` chunk into a
  # 4:2:0 Y'CbCr reconstruction buffer and converts it to NRGBA. When an
  # `ALPH` chunk is present, `CrImage::WEBP::Decoder` supplies the alpha
  # plane separately.
  class Decoder
    @header : FrameHeader
    @mb_cols : Int32
    @mb_rows : Int32
    @dequant : Array(Array(Int32))
    @y_stride : Int32
    @uv_stride : Int32
    @y_origin : Int32
    @uv_origin : Int32
    @y : Bytes
    @u : Bytes
    @v : Bytes
    @mb_info : Array(Array(MacroblockInfo))
    @left_context : Array(Int32)
    @above_context : Array(Array(Int32))

    def initialize(@io : IO, @guard : DecompressionGuard::Guard? = nil)
      @header = FrameHeader.new
      @mb_cols = 0
      @mb_rows = 0
      @dequant = [] of Array(Int32)
      @y_stride = 0
      @uv_stride = 0
      @y_origin = 0
      @uv_origin = 0
      @y = Bytes.empty
      @u = Bytes.empty
      @v = Bytes.empty
      @mb_info = [] of Array(MacroblockInfo)
      @left_context = Array(Int32).new(9, 0)
      @above_context = [] of Array(Int32)
    end

    # Reads the VP8 keyframe dimensions without decoding any macroblocks.
    def decode_config : CrImage::Config
      dims = FrameHeader.read_dimensions(@io)
      CrImage::Config.new(
        color_model: CrImage::Color.ycbcr_model,
        width: dims.width,
        height: dims.height
      )
    end

    def decode : CrImage::Image
      buffer = IO::Memory.new
      IO.copy(@io, buffer)
      data = buffer.to_slice
      raise FormatError.new("Invalid VP8 frame: empty chunk") if data.size < 10

      header = FrameHeader.new
      mode_reader, token_readers = header.decode(IO::Memory.new(data), data.size, @guard)
      @header = header
      @mb_cols = (header.width + 15) // 16
      @mb_rows = (header.height + 15) // 16
      @dequant = header.dequant_factors

      @y_stride = @mb_cols * 16 + 32
      @uv_stride = @mb_cols * 8 + 32
      @y_origin = 16 * @y_stride + 16
      @uv_origin = 16 * @uv_stride + 16
      @y = Bytes.new(@y_stride * (@mb_rows * 16 + 32), 127_u8)
      @u = Bytes.new(@uv_stride * (@mb_rows * 8 + 32), 127_u8)
      @v = Bytes.new(@uv_stride * (@mb_rows * 8 + 32), 127_u8)
      fill_left_border(@y, @y_origin, @y_stride, @mb_rows * 16)
      fill_left_border(@u, @uv_origin, @uv_stride, @mb_rows * 8)
      fill_left_border(@v, @uv_origin, @uv_stride, @mb_rows * 8)

      @mb_info = Array(Array(MacroblockInfo)).new(@mb_rows) do
        Array(MacroblockInfo).new(@mb_cols) { empty_mb }
      end

      @left_context = Array(Int32).new(9, 0)
      @above_context = Array(Array(Int32)).new(@mb_cols) { Array(Int32).new(9, 0) }

      decode_macroblocks(mode_reader, token_readers)
      filter_macroblocks
      image = ColorConversion.to_nrgba(@y, @y_origin, @y_stride,
        @u, @v, @uv_origin, @uv_stride,
        @header.width, @header.height)
      @guard.try(&.add_decompressed(4 * @header.width * @header.height))
      image
    end

    private def empty_mb : MacroblockInfo
      MacroblockInfo.new(DC_PRED, DC_PRED, Array(Int32).new(16, B_DC_PRED), 0, false)
    end

    private def fill_left_border(plane : Bytes, origin : Int32, stride : Int32, height : Int32) : Nil
      row = origin - stride
      (height + 1).times do
        plane[row - 1] = Prediction::LEFT_BORDER
        row += stride
      end
      plane[origin - stride - 1] = Prediction::TOPLEFT_BORDER
    end

    private def decode_macroblocks(mode_reader : BoolDecoder,
                                   token_readers : Array(BoolDecoder)) : Nil
      @mb_rows.times do |row|
        @left_context.fill(0)
        left_mb = empty_mb
        token_reader = token_readers[row & (token_readers.size - 1)]

        @mb_cols.times do |col|
          above_mb = row > 0 ? @mb_info[row - 1][col] : empty_mb
          seg = @header.segmentation
          segment_id = if seg.update_map
                         read_segment_id(mode_reader, seg.tree_probs)
                       else
                         0
                       end
          skip_coeff = @header.coeff_skip_enabled ? mode_reader.read_bool(@header.coeff_skip_prob) : false

          y_mode = mode_reader.read_tree(KF_Y_MODE_TREE, KF_Y_MODE_PROBS)
          b_modes = Array(Int32).new(16, B_DC_PRED)
          if y_mode == B_PRED
            16.times do |i|
              a = above_block_mode(above_mb, b_modes, i)
              l = left_block_mode(left_mb, b_modes, i)
              b_modes[i] = mode_reader.read_tree(B_MODE_TREE, KF_B_MODE_PROBS[a * 90 + l * 9, 9])
            end
          end
          uv_mode = mode_reader.read_tree(UV_MODE_TREE, KF_UV_MODE_PROBS)

          mb = MacroblockInfo.new(y_mode, uv_mode, b_modes, segment_id, false)
          @mb_info[row][col] = mb

          y_offset = @y_origin + (row * @y_stride + col) * 16
          u_offset = @uv_origin + (row * @uv_stride + col) * 8
          v_offset = u_offset

          if col == 0
            Prediction.fixup_left(@y, y_offset, @y_stride, 16, row, y_mode)
            Prediction.fixup_left(@u, u_offset, @uv_stride, 8, row, uv_mode)
            Prediction.fixup_left(@v, v_offset, @uv_stride, 8, row, uv_mode)
          end
          if row == 0
            Prediction.fixup_above(@y, y_offset, @y_stride, 16, col, y_mode)
            Prediction.fixup_above(@u, u_offset, @uv_stride, 8, col, uv_mode)
            Prediction.fixup_above(@v, v_offset, @uv_stride, 8, col, uv_mode)
          end

          coeffs, has_coeffs = decode_residue(token_reader, mb, col, skip_coeff)
          mb = MacroblockInfo.new(y_mode, uv_mode, b_modes, segment_id, has_coeffs.any?)
          @mb_info[row][col] = mb
          reconstruct(y_offset, u_offset, v_offset, mb, coeffs)

          left_mb = mb
        end
      end
    end

    private def above_block_mode(above_mb : MacroblockInfo,
                                 b_modes : Array(Int32), b : Int32) : Int32
      if b < 4
        case above_mb.y_mode
        when DC_PRED then B_DC_PRED
        when V_PRED  then B_VE_PRED
        when H_PRED  then B_HE_PRED
        when TM_PRED then B_TM_PRED
        when B_PRED  then above_mb.b_modes[b + 12]
        else              B_DC_PRED
        end
      else
        b_modes[b - 4]
      end
    end

    private def left_block_mode(left_mb : MacroblockInfo,
                                b_modes : Array(Int32), b : Int32) : Int32
      if (b & 3) == 0
        case left_mb.y_mode
        when DC_PRED then B_DC_PRED
        when V_PRED  then B_VE_PRED
        when H_PRED  then B_HE_PRED
        when TM_PRED then B_TM_PRED
        when B_PRED  then left_mb.b_modes[b + 3]
        else              B_DC_PRED
        end
      else
        b_modes[b - 1]
      end
    end

    # Decodes the 24 (or 25 with Y2) residual coefficient blocks for a
    # macroblock (RFC 6386 §13). Returns the dequantized coefficients and
    # per-block non-empty flags used by the loop filter.
    private def decode_residue(reader : BoolDecoder, mb : MacroblockInfo,
                               col : Int32, skip_coeff : Bool) : {Array(Int32), Array(Bool)}
      coeffs = Array(Int32).new(25 * 16, 0)
      has_coeffs = Array(Bool).new(25, false)
      if skip_coeff
        @left_context[0, 8].fill(0)
        @above_context[col][0, 8].fill(0)
        return {coeffs, has_coeffs} if mb.y_mode == B_PRED
        @left_context[8] = 0
        @above_context[col][8] = 0
        return {coeffs, has_coeffs}
      end

      dqf = @dequant[mb.segment_id]
      type, i, stop = if mb.y_mode == B_PRED
                        {3_i32, 0_i32, 16_i32}
                      else
                        {1_i32, 24_i32, 24_i32}
                      end

      loop do
        t = @left_context[LEFT_CONTEXT_INDEX[i]] + @above_context[col][ABOVE_CONTEXT_INDEX[i]]
        block_base = i * 16
        has_coeffs[i] = decode_block_tokens(reader, @header.coeff_probs,
          type, t, dqf, coeffs, block_base)
        nonzero = has_coeffs[i] ? 1 : 0
        @left_context[LEFT_CONTEXT_INDEX[i]] = nonzero
        @above_context[col][ABOVE_CONTEXT_INDEX[i]] = nonzero
        i += 1
        if i == 25
          type = 0
          i = 0
          stop = 16
        elsif i == 16
          type = 2
          stop = 24
        end
        break if i >= stop
      end

      {coeffs, has_coeffs}
    end

    private def decode_block_tokens(reader : BoolDecoder, probs : Array(UInt8),
                                    type : Int32, neighbor_context : Int32,
                                    dqf : Array(Int32), coeffs : Array(Int32),
                                    base : Int32) : Bool
      type_base = type * COEFF_BANDS * PREV_CONTEXTS * ENTROPY_NODES
      dqf_base = case type
                 when 1 then 2 # Y2
                 when 2 then 4 # U/V
                 else        0 # Y1
                 end
      c = type == 0 ? 1 : 0
      prob_offset = type_base + neighbor_context * ENTROPY_NODES + BANDS_X[c]
      has_nonzero = false

      loop do
        # EOB_CONTEXT_NODE is only checked on entry to each coefficient.
        break unless reader.read_bool(probs[prob_offset])

        # ZERO_CONTEXT_NODE: skip consecutive zeros; context resets to 0.
        loop do
          break if reader.read_bool(probs[prob_offset + 1])
          c += 1
          break if c >= 16
          prob_offset = type_base + BANDS_X[c]
        end
        break if c >= 16

        # Token tree, starting at ONE_CONTEXT_NODE (index 4 in the tree).
        node = 4
        loop do
          branch = reader.read_bool(probs[prob_offset + (node >> 1)])
          node = TOKEN_TREE[node + (branch ? 1 : 0)]
          break if node <= 0
        end
        token = -node
        val = extra_bits(token, reader)
        sign = reader.read_bool(128_u8) ? -val : val
        coeffs[base + ZIGZAG[c]] = sign * dqf[dqf_base + (c == 0 ? 0 : 1)]
        has_nonzero = true
        c += 1
        break if c >= 16

        # After the first coefficient, context reflects the last magnitude.
        context = token == ONE_TOKEN ? ENTROPY_NODES : 2 * ENTROPY_NODES
        prob_offset = type_base + context + BANDS_X[c]
      end

      has_nonzero
    end

    # Segment ID tree (RFC 6386 §9.3): first branch selects segments 2/3 vs 0/1.
    private def read_segment_id(reader : BoolDecoder, probs : Array(UInt8)) : Int32
      if reader.read_bool(probs[0])
        2 + (reader.read_bool(probs[2]) ? 1 : 0)
      else
        reader.read_bool(probs[1]) ? 1 : 0
      end
    end

    # Coefficient token tree (RFC 6386 §13.2), with leaf = -token.
    TOKEN_TREE = [
      -EOB_TOKEN, 2,
      -ZERO_TOKEN, 4,
      -ONE_TOKEN, 6,
      8, 12,
      -TWO_TOKEN, 10,
      -THREE_TOKEN, -4,
      14, 16,
      -5, -6,
      18, 20,
      -7, -8,
      -9, -10,
    ]

    private def extra_bits(token : Int32, reader : BoolDecoder) : Int32
      idx = token - 5 # DCT_VAL_CATEGORY1 = 5
      return EXTRABITS_MIN[token] if idx < 0 || idx > 5

      val = EXTRABITS_MIN[token]
      probs = EXTRABITS_PROBS[token]
      EXTRABITS_LENGTH[token].downto(0) do |i|
        val += (reader.read_bool(probs[i]) ? 1 : 0) << i
      end
      val
    end

    private def reconstruct(y_offset : Int32, u_offset : Int32, v_offset : Int32,
                            mb : MacroblockInfo, coeffs : Array(Int32)) : Nil
      if mb.y_mode == B_PRED
        Prediction.copy_down(@y, y_offset, @y_stride)
        16.times do |i|
          block_offset = y_offset + (i // 4) * 4 * @y_stride + (i & 3) * 4
          Prediction.predict(@y, block_offset, @y_stride, 4, mb.b_modes[i])
          Transform.inverse_dct_add(@y, block_offset, @y_stride, coeffs[i * 16, 16])
        end
      else
        Prediction.predict(@y, y_offset, @y_stride, 16, mb.y_mode)
        y2 = Array(Int32).new(16, 0)
        Transform.inverse_walsh(coeffs[24 * 16, 16], y2)
        16.times do |i|
          coeffs[i * 16] = y2[i]
          block_offset = y_offset + (i // 4) * 4 * @y_stride + (i & 3) * 4
          Transform.inverse_dct_add(@y, block_offset, @y_stride, coeffs[i * 16, 16])
        end
      end

      Prediction.predict(@u, u_offset, @uv_stride, 8, mb.uv_mode)
      Prediction.predict(@v, v_offset, @uv_stride, 8, mb.uv_mode)
      4.times do |i|
        block_offset = u_offset + (i // 2) * 4 * @uv_stride + (i & 1) * 4
        Transform.inverse_dct_add(@u, block_offset, @uv_stride, coeffs[(16 + i) * 16, 16])
      end
      4.times do |i|
        block_offset = v_offset + (i // 2) * 4 * @uv_stride + (i & 1) * 4
        Transform.inverse_dct_add(@v, block_offset, @uv_stride, coeffs[(20 + i) * 16, 16])
      end
    end

    private def filter_macroblocks : Nil
      return if @header.loop_filter.level == 0

      @mb_rows.times do |row|
        @mb_cols.times do |col|
          y_offset = @y_origin + (row * @y_stride + col) * 16
          u_offset = @uv_origin + (row * @uv_stride + col) * 8
          LoopFiltering.filter_macroblock(@y, y_offset, @y_stride,
            @u, u_offset,
            @v, u_offset, @uv_stride,
            @mb_info[row][col], @header, col, row)
        end
      end
    end
  end
end
