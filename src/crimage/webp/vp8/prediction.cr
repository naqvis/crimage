module CrImage::WEBP::VP8
  # Keyframe intra prediction (RFC 6386 §12).
  #
  # All predictors operate on padded Y'CbCr planes: `offset` is the index of
  # the top-left pixel of the predicted block, so the already-reconstructed
  # row above and column to the left are always addressable.
  module Prediction
    # Border values used when predicting the first row or column (RFC 6386 §12).
    TOP_BORDER     = 127_u8
    LEFT_BORDER    = 129_u8
    TOPLEFT_BORDER = 127_u8

    def self.predict(plane : Bytes, offset : Int32, stride : Int32,
                     n : Int32, mode : Int32) : Nil
      if n == 4
        # 4x4 subblock modes (RFC 6386 §11.2); their numeric values overlap
        # the 16x16 mode constants, so they must be dispatched separately.
        case mode
        when B_DC_PRED then predict_dc(plane, offset, stride, 4)
        when B_TM_PRED then predict_tm(plane, offset, stride, 4)
        when B_VE_PRED then predict_ve_4x4(plane, offset, stride)
        when B_HE_PRED then predict_he_4x4(plane, offset, stride)
        when B_LD_PRED then predict_ld_4x4(plane, offset, stride)
        when B_RD_PRED then predict_rd_4x4(plane, offset, stride)
        when B_VR_PRED then predict_vr_4x4(plane, offset, stride)
        when B_VL_PRED then predict_vl_4x4(plane, offset, stride)
        when B_HD_PRED then predict_hd_4x4(plane, offset, stride)
        when B_HU_PRED then predict_hu_4x4(plane, offset, stride)
        else                raise FormatError.new("Invalid VP8 subblock mode #{mode}")
        end
      else
        case mode
        when DC_PRED then predict_dc(plane, offset, stride, n)
        when V_PRED  then predict_v(plane, offset, stride, n)
        when H_PRED  then predict_h(plane, offset, stride, n)
        when TM_PRED then predict_tm(plane, offset, stride, n)
        else              raise FormatError.new("Invalid VP8 prediction mode #{mode}")
        end
      end
    end

    private def self.above(plane : Bytes, offset : Int32, stride : Int32, i : Int32) : Int32
      plane[offset - stride + i].to_i32
    end

    private def self.left(plane : Bytes, offset : Int32, stride : Int32, i : Int32) : Int32
      plane[offset + i * stride - 1].to_i32
    end

    private def self.avg2(a : Int32, b : Int32) : Int32
      (a + b + 1) >> 1
    end

    private def self.avg3(a : Int32, b : Int32, c : Int32) : Int32
      (a + 2 * b + c + 2) >> 2
    end

    private def self.clamp255(value : Int32) : UInt8
      (value < 0 ? 0 : (value > 255 ? 255 : value)).to_u8
    end

    private def self.predict_dc(plane : Bytes, offset : Int32, stride : Int32, n : Int32) : Nil
      sum = 0
      n.times do |i|
        sum += left(plane, offset, stride, i) + above(plane, offset, stride, i)
      end
      dc = clamp255((sum + n) >> (n == 16 ? 5 : (n == 8 ? 4 : 3)))
      n.times do |row|
        base = offset + row * stride
        n.times { |col| plane[base + col] = dc }
      end
    end

    private def self.predict_v(plane : Bytes, offset : Int32, stride : Int32, n : Int32) : Nil
      n.times do |row|
        base = offset + row * stride
        n.times { |col| plane[base + col] = plane[offset - stride + col] }
      end
    end

    private def self.predict_h(plane : Bytes, offset : Int32, stride : Int32, n : Int32) : Nil
      n.times do |row|
        value = plane[offset + row * stride - 1]
        base = offset + row * stride
        n.times { |col| plane[base + col] = value }
      end
    end

    private def self.predict_tm(plane : Bytes, offset : Int32, stride : Int32, n : Int32) : Nil
      corner = above(plane, offset, stride, -1)
      n.times do |row|
        base = offset + row * stride
        l = left(plane, offset, stride, row)
        n.times do |col|
          plane[base + col] = clamp255(l + above(plane, offset, stride, col) - corner)
        end
      end
    end

    private def self.predict_ve_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      4.times do |col|
        value = avg3(above(plane, offset, stride, col - 1),
          above(plane, offset, stride, col),
          above(plane, offset, stride, col + 1))
        4.times { |row| plane[offset + row * stride + col] = value.to_u8 }
      end
    end

    private def self.predict_he_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      4.times do |row|
        value = if row < 3
                  avg3(left(plane, offset, stride, row - 1),
                    left(plane, offset, stride, row),
                    left(plane, offset, stride, row + 1))
                else
                  (left(plane, offset, stride, row - 1) +
                    3 * left(plane, offset, stride, row) + 2) >> 2
                end
        4.times { |col| plane[offset + row * stride + col] = value.to_u8 }
      end
    end

    private def self.predict_ld_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      a = 8.times.map { |i| above(plane, offset, stride, i) }.to_a
      p = [
        avg3(a[0], a[1], a[2]), avg3(a[1], a[2], a[3]),
        avg3(a[2], a[3], a[4]), avg3(a[3], a[4], a[5]),
        avg3(a[4], a[5], a[6]), avg3(a[5], a[6], a[7]),
        avg3(a[6], a[7], a[7]),
      ]
      rows = [
        [p[0], p[1], p[2], p[3]],
        [p[1], p[2], p[3], p[4]],
        [p[2], p[3], p[4], p[5]],
        [p[3], p[4], p[5], p[6]],
      ]
      write_4x4(plane, offset, stride, rows)
    end

    private def self.predict_rd_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      am1 = above(plane, offset, stride, -1)
      a0 = above(plane, offset, stride, 0)
      a1 = above(plane, offset, stride, 1)
      a2 = above(plane, offset, stride, 2)
      a3 = above(plane, offset, stride, 3)
      l0 = left(plane, offset, stride, 0)
      l1 = left(plane, offset, stride, 1)
      l2 = left(plane, offset, stride, 2)
      l3 = left(plane, offset, stride, 3)

      p0 = avg3(l0, am1, a0)
      p1 = avg3(am1, a0, a1)
      p2 = avg3(a0, a1, a2)
      p3 = avg3(a1, a2, a3)
      p4 = avg3(l1, l0, am1)
      p5 = avg3(l2, l1, l0)
      p6 = avg3(l3, l2, l1)

      write_4x4(plane, offset, stride, [
        [p0, p1, p2, p3],
        [p4, p0, p1, p2],
        [p5, p4, p0, p1],
        [p6, p5, p4, p0],
      ])
    end

    private def self.predict_vr_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      am1 = above(plane, offset, stride, -1)
      a = 4.times.map { |i| above(plane, offset, stride, i) }.to_a
      l0 = left(plane, offset, stride, 0)
      l1 = left(plane, offset, stride, 1)
      l2 = left(plane, offset, stride, 2)

      p0 = avg2(am1, a[0])
      p1 = avg2(a[0], a[1])
      p2 = avg2(a[1], a[2])
      p3 = avg2(a[2], a[3])
      p4 = avg3(l0, am1, a[0])
      p5 = avg3(am1, a[0], a[1])
      p6 = avg3(a[0], a[1], a[2])
      p7 = avg3(a[1], a[2], a[3])
      p8 = avg3(l1, l0, am1)
      p9 = avg3(l2, l1, l0)

      write_4x4(plane, offset, stride, [
        [p0, p1, p2, p3],
        [p4, p5, p6, p7],
        [p8, p0, p1, p2],
        [p9, p4, p5, p6],
      ])
    end

    private def self.predict_vl_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      a = 8.times.map { |i| above(plane, offset, stride, i) }.to_a
      p0 = avg2(a[0], a[1])
      p1 = avg2(a[1], a[2])
      p2 = avg2(a[2], a[3])
      p3 = avg2(a[3], a[4])
      p4 = avg3(a[0], a[1], a[2])
      p5 = avg3(a[1], a[2], a[3])
      p6 = avg3(a[2], a[3], a[4])
      p7 = avg3(a[3], a[4], a[5])
      p8 = avg3(a[4], a[5], a[6])
      p9 = avg3(a[5], a[6], a[7])

      write_4x4(plane, offset, stride, [
        [p0, p1, p2, p3],
        [p4, p5, p6, p7],
        [p1, p2, p3, p8],
        [p5, p6, p7, p9],
      ])
    end

    private def self.predict_hd_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      am1 = above(plane, offset, stride, -1)
      a0 = above(plane, offset, stride, 0)
      a1 = above(plane, offset, stride, 1)
      a2 = above(plane, offset, stride, 2)
      l0 = left(plane, offset, stride, 0)
      l1 = left(plane, offset, stride, 1)
      l2 = left(plane, offset, stride, 2)
      l3 = left(plane, offset, stride, 3)

      p0 = avg2(l0, am1)
      p1 = avg3(l0, am1, a0)
      p2 = avg3(am1, a0, a1)
      p3 = avg3(a0, a1, a2)
      p4 = avg2(l1, l0)
      p5 = avg3(l1, l0, am1)
      p6 = avg2(l2, l1)
      p7 = avg3(l2, l1, l0)
      p8 = avg2(l3, l2)
      p9 = avg3(l3, l2, l1)

      write_4x4(plane, offset, stride, [
        [p0, p1, p2, p3],
        [p4, p5, p0, p1],
        [p6, p7, p4, p5],
        [p8, p9, p6, p7],
      ])
    end

    private def self.predict_hu_4x4(plane : Bytes, offset : Int32, stride : Int32) : Nil
      l0 = left(plane, offset, stride, 0)
      l1 = left(plane, offset, stride, 1)
      l2 = left(plane, offset, stride, 2)
      l3 = left(plane, offset, stride, 3)

      p0 = avg2(l0, l1)
      p1 = avg3(l0, l1, l2)
      p2 = avg2(l1, l2)
      p3 = avg3(l1, l2, l3)
      p4 = avg2(l2, l3)
      p5 = avg3(l2, l3, l3)

      write_4x4(plane, offset, stride, [
        [p0, p1, p2, p3],
        [p2, p3, p4, p5],
        [p4, p5, l3, l3],
        [l3, l3, l3, l3],
      ])
    end

    private def self.write_4x4(plane : Bytes, offset : Int32, stride : Int32,
                               rows : Array(Array(Int32))) : Nil
      4.times do |row|
        base = offset + row * stride
        4.times { |col| plane[base + col] = clamp255(rows[row][col]) }
      end
    end

    # Initializes the out-of-frame pixels on the left of the first macroblock
    # column (RFC 6386 §12, fixup_left).
    def self.fixup_left(plane : Bytes, offset : Int32, stride : Int32,
                        width : Int32, row : Int32, mode : Int32) : Nil
      if mode == DC_PRED && row > 0
        width.times do |i|
          plane[offset + i * stride - 1] = plane[offset - stride + i]
        end
      else
        (-1..width).each do |i|
          plane[offset + i * stride - stride - 1] = LEFT_BORDER
        end
      end
    end

    # Initializes the out-of-frame pixels above the first macroblock row
    # (RFC 6386 §12, fixup_above).
    def self.fixup_above(plane : Bytes, offset : Int32, stride : Int32,
                         width : Int32, col : Int32, mode : Int32) : Nil
      if mode == DC_PRED && col > 0
        width.times do |i|
          plane[offset - stride + i] = plane[offset + i * stride - 1]
        end
      else
        (0..width).each do |i|
          plane[offset - stride - 1 + i] = TOP_BORDER
        end
      end

      4.times { |i| plane[offset - stride + width + i] = TOP_BORDER }
    end

    # Propagates the four pixels above-right of subblock 3 to the same
    # positions above-right of subblocks 7, 11 and 15 (RFC 6386 §12).
    def self.copy_down(plane : Bytes, offset : Int32, stride : Int32) : Nil
      base = offset + 16 - stride
      pixels = 4.times.map { |i| plane[base + i] }.to_a
      [4, 8, 12].each do |rows|
        dst = base + rows * stride
        4.times { |i| plane[dst + i] = pixels[i] }
      end
    end
  end
end
