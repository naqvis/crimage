module CrImage::WEBP::VP8
  # Inverse transforms and reconstruction for VP8 (RFC 6386 §14).
  #
  # VP8 mandates exact integer arithmetic for the 4x4 inverse WHT (Y2 DC
  # block) and 4x4 inverse DCT so that all conforming decoders produce
  # bit-identical reconstructed pixels.
  module Transform
    COSPI8SQRT2MINUS1 = 20091
    SINPI8SQRT2       = 35468

    # 4x4 inverse Walsh-Hadamard transform; writes 16 dequantized Y2 DC
    # coefficients into `output` (row-major).
    def self.inverse_walsh(coeffs : Indexable(Int32), output : Array(Int32)) : Nil
      4.times do |i|
        ip = i
        a1 = coeffs[ip] + coeffs[ip + 12]
        b1 = coeffs[ip + 4] + coeffs[ip + 8]
        c1 = coeffs[ip + 4] - coeffs[ip + 8]
        d1 = coeffs[ip] - coeffs[ip + 12]

        output[ip] = a1 + b1
        output[ip + 4] = c1 + d1
        output[ip + 8] = a1 - b1
        output[ip + 12] = d1 - c1
      end

      4.times do |i|
        base = i * 4
        a1 = output[base] + output[base + 3]
        b1 = output[base + 1] + output[base + 2]
        c1 = output[base + 1] - output[base + 2]
        d1 = output[base] - output[base + 3]

        output[base] = (a1 + b1 + 3) >> 3
        output[base + 1] = (c1 + d1 + 3) >> 3
        output[base + 2] = (a1 - b1 + 3) >> 3
        output[base + 3] = (d1 - c1 + 3) >> 3
      end
    end

    # Applies the 4x4 inverse DCT to `coeffs` and adds the residual to the
    # predicted pixels at `offset` in `plane`, clamping each sample to 0..255.
    def self.inverse_dct_add(plane : Bytes, offset : Int32, stride : Int32,
                             coeffs : Indexable(Int32)) : Nil
      tmp = Array(Int32).new(16, 0)

      # Vertical (column) pass; result is transposed into `tmp`.
      4.times do |col|
        a1 = coeffs[col] + coeffs[col + 8]
        b1 = coeffs[col] - coeffs[col + 8]

        temp1 = (coeffs[col + 4] * SINPI8SQRT2) >> 16
        temp2 = coeffs[col + 12] + ((coeffs[col + 12] * COSPI8SQRT2MINUS1) >> 16)
        c1 = temp1 - temp2

        temp1 = coeffs[col + 4] + ((coeffs[col + 4] * COSPI8SQRT2MINUS1) >> 16)
        temp2 = (coeffs[col + 12] * SINPI8SQRT2) >> 16
        d1 = temp1 + temp2

        tmp[col] = a1 + d1
        tmp[col + 4] = b1 + c1
        tmp[col + 8] = b1 - c1
        tmp[col + 12] = a1 - d1
      end

      # Horizontal (row) pass, plus prediction and clamping.
      4.times do |row|
        c = row * 4
        a1 = tmp[c] + tmp[c + 2]
        b1 = tmp[c] - tmp[c + 2]

        temp1 = (tmp[c + 1] * SINPI8SQRT2) >> 16
        temp2 = tmp[c + 3] + ((tmp[c + 3] * COSPI8SQRT2MINUS1) >> 16)
        coefficient1 = temp1 - temp2

        temp1 = tmp[c + 1] + ((tmp[c + 1] * COSPI8SQRT2MINUS1) >> 16)
        temp2 = (tmp[c + 3] * SINPI8SQRT2) >> 16
        d1 = temp1 + temp2

        p = offset + row * stride
        plane[p] = clamp255(plane[p].to_i32 + ((a1 + d1 + 4) >> 3)).to_u8
        plane[p + 3] = clamp255(plane[p + 3].to_i32 + ((a1 - d1 + 4) >> 3)).to_u8
        plane[p + 1] = clamp255(plane[p + 1].to_i32 + ((b1 + coefficient1 + 4) >> 3)).to_u8
        plane[p + 2] = clamp255(plane[p + 2].to_i32 + ((b1 - coefficient1 + 4) >> 3)).to_u8
      end
    end

    private def self.clamp255(value : Int32) : Int32
      value < 0 ? 0 : (value > 255 ? 255 : value)
    end
  end
end
