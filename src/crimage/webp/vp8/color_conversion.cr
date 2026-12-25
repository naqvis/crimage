module CrImage::WEBP::VP8
  # Y'CbCr 4:2:0 to NRGBA conversion for VP8 lossy images.
  #
  # Uses libwebp's fancy separable chroma upsampler (3:1 / 1:3 weights in both
  # dimensions with edge replication) and the ITU-R BT.601 limited-range
  # color matrix.
  module ColorConversion
    # Upsamples a 4:2:0 chroma plane of `cw x ch` samples to `width x height`
    # samples in raster order, clamping outside-edge accesses to the border.
    def self.upsample_chroma(plane : Bytes, origin : Int32, stride : Int32,
                             width : Int32, height : Int32) : Bytes
      cw = (width + 1) // 2
      ch = (height + 1) // 2
      out = Bytes.new(width * height)

      height.times do |y|
        cy = y // 2
        y_even = (y & 1) == 0
        vy = y_even ? -1 : 0
        v0, v1 = y_even ? {1, 3} : {3, 1}

        width.times do |x|
          cx = x // 2
          x_even = (x & 1) == 0
          hx = x_even ? -1 : 0
          w0, w1 = x_even ? {3, 9} : {9, 3}

          r0 = w0 * sample(plane, origin, stride, cw, ch, cy + vy, cx + hx) +
               w1 * sample(plane, origin, stride, cw, ch, cy + vy, cx + hx + 1)
          r1 = w0 * sample(plane, origin, stride, cw, ch, cy + vy + 1, cx + hx) +
               w1 * sample(plane, origin, stride, cw, ch, cy + vy + 1, cx + hx + 1)

          # Horizontal weights sum to 12, vertical to 4 -> divide by 48.
          out[y * width + x] = ((v0 * r0 + v1 * r1 + 24) // 48).to_u8
        end
      end

      out
    end

    private def self.sample(plane : Bytes, origin : Int32, stride : Int32,
                            cw : Int32, ch : Int32, cy : Int32, cx : Int32) : Int32
      y = cy.clamp(0, ch - 1)
      x = cx.clamp(0, cw - 1)
      plane[origin + y * stride + x].to_i32
    end

    def self.to_nrgba(y_plane : Bytes, y_origin : Int32, y_stride : Int32,
                      u_plane : Bytes, v_plane : Bytes, uv_origin : Int32,
                      uv_stride : Int32, width : Int32, height : Int32) : CrImage::NRGBA
      u = upsample_chroma(u_plane, uv_origin, uv_stride, width, height)
      v = upsample_chroma(v_plane, uv_origin, uv_stride, width, height)

      img = CrImage::NRGBA.new(CrImage.rect(0, 0, width, height))
      pix = img.pix

      height.times do |y|
        y_row = y_origin + y * y_stride
        width.times do |x|
          luma = y_plane[y_row + x].to_i32 - 16
          cb = u[y * width + x].to_i32 - 128
          cr = v[y * width + x].to_i32 - 128

          r = ((19077 * luma + 26149 * cr + 8192) >> 14).clamp(0, 255)
          g = ((19077 * luma - 6419 * cb - 13320 * cr + 8192) >> 14).clamp(0, 255)
          b = ((19077 * luma + 33050 * cb + 8192) >> 14).clamp(0, 255)

          idx = (y * width + x) * 4
          pix[idx] = r.to_u8
          pix[idx + 1] = g.to_u8
          pix[idx + 2] = b.to_u8
          pix[idx + 3] = 255_u8
        end
      end

      img
    end
  end
end
