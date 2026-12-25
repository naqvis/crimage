module CrImage::WEBP::VP8
  # VP8 deblocking loop filter (RFC 6386 §15).
  #
  # Implements both the normal and simple filters, including per-macroblock
  # segmentation and mode deltas. For a keyframe the reference frame is always
  # CURRENT_FRAME, so only the first ref/mode delta entries are used.
  module LoopFiltering
    def self.filter_macroblock(y_plane : Bytes, y_offset : Int32, y_stride : Int32,
                               u_plane : Bytes, u_offset : Int32,
                               v_plane : Bytes, v_offset : Int32, uv_stride : Int32,
                               mb : MacroblockInfo, header : FrameHeader,
                               col : Int32, row : Int32) : Nil
      lf = header.loop_filter
      seg = header.segmentation
      filter_level = lf.level
      if seg.enabled
        filter_level = if seg.absolute
                         seg.loop_filter_levels[mb.segment_id]
                       else
                         filter_level + seg.loop_filter_levels[mb.segment_id]
                       end
      end
      filter_level = filter_level.clamp(0, 63)

      if lf.delta_enabled
        filter_level += lf.ref_delta[0]
        filter_level += lf.mode_delta[0] if mb.y_mode == B_PRED
      end
      filter_level = filter_level.clamp(0, 63)
      return if filter_level == 0

      interior = filter_level
      if lf.sharpness > 0
        interior >>= lf.sharpness > 4 ? 2 : 1
        cap = 9 - lf.sharpness
        interior = cap if interior > cap
      end
      interior = 1 if interior < 1
      hev = (filter_level >= 15 ? 1 : 0) + (filter_level >= 40 ? 1 : 0)

      subblock_edges = mb.eob_nonzero || mb.y_mode == B_PRED
      edge = filter_level + 2

      if lf.use_simple
        mb_limit = (filter_level + 2) * 2 + interior
        b_limit = filter_level * 2 + interior
        if col > 0
          filter_v_edge_simple(y_plane, y_offset, y_stride, 16, mb_limit)
        end
        if subblock_edges
          filter_v_edge_simple(y_plane, y_offset + 4, y_stride, 16, b_limit)
          filter_v_edge_simple(y_plane, y_offset + 8, y_stride, 16, b_limit)
          filter_v_edge_simple(y_plane, y_offset + 12, y_stride, 16, b_limit)
        end
        if row > 0
          filter_h_edge_simple(y_plane, y_offset, y_stride, 16, mb_limit)
        end
        if subblock_edges
          filter_h_edge_simple(y_plane, y_offset + 4 * y_stride, y_stride, 16, b_limit)
          filter_h_edge_simple(y_plane, y_offset + 8 * y_stride, y_stride, 16, b_limit)
          filter_h_edge_simple(y_plane, y_offset + 12 * y_stride, y_stride, 16, b_limit)
        end
      else
        if col > 0
          filter_mb_v_edge(y_plane, y_offset, y_stride, 16, edge, interior, hev)
          filter_mb_v_edge(u_plane, u_offset, uv_stride, 8, edge, interior, hev)
          filter_mb_v_edge(v_plane, v_offset, uv_stride, 8, edge, interior, hev)
        end
        if subblock_edges
          filter_subblock_v_edge(y_plane, y_offset + 4, y_stride, 16, filter_level, interior, hev)
          filter_subblock_v_edge(y_plane, y_offset + 8, y_stride, 16, filter_level, interior, hev)
          filter_subblock_v_edge(y_plane, y_offset + 12, y_stride, 16, filter_level, interior, hev)
          filter_subblock_v_edge(u_plane, u_offset + 4, uv_stride, 8, filter_level, interior, hev)
          filter_subblock_v_edge(v_plane, v_offset + 4, uv_stride, 8, filter_level, interior, hev)
        end
        if row > 0
          filter_mb_h_edge(y_plane, y_offset, y_stride, 16, edge, interior, hev)
          filter_mb_h_edge(u_plane, u_offset, uv_stride, 8, edge, interior, hev)
          filter_mb_h_edge(v_plane, v_offset, uv_stride, 8, edge, interior, hev)
        end
        if subblock_edges
          filter_subblock_h_edge(y_plane, y_offset + 4 * y_stride, y_stride, 16, filter_level, interior, hev)
          filter_subblock_h_edge(y_plane, y_offset + 8 * y_stride, y_stride, 16, filter_level, interior, hev)
          filter_subblock_h_edge(y_plane, y_offset + 12 * y_stride, y_stride, 16, filter_level, interior, hev)
          filter_subblock_h_edge(u_plane, u_offset + 4 * uv_stride, uv_stride, 8, filter_level, interior, hev)
          filter_subblock_h_edge(v_plane, v_offset + 4 * uv_stride, uv_stride, 8, filter_level, interior, hev)
        end
      end
    end

    private def self.abs_diff(a : Int32, b : Int32) : Int32
      (a - b).abs
    end

    private def self.high_edge_variance(plane : Bytes, offset : Int32, stride : Int32,
                                        threshold : Int32) : Bool
      abs_diff(plane[offset - 2 * stride].to_i32, plane[offset - stride].to_i32) > threshold ||
        abs_diff(plane[offset + stride].to_i32, plane[offset].to_i32) > threshold
    end

    private def self.simple_threshold(plane : Bytes, offset : Int32, stride : Int32,
                                      limit : Int32) : Bool
      abs_diff(plane[offset - stride].to_i32, plane[offset].to_i32) * 2 +
        (abs_diff(plane[offset - 2 * stride].to_i32, plane[offset + stride].to_i32) >> 1) <= limit
    end

    private def self.normal_threshold(plane : Bytes, offset : Int32, stride : Int32,
                                      edge_limit : Int32, interior_limit : Int32) : Bool
      return false unless simple_threshold(plane, offset, stride, 2 * edge_limit + interior_limit)

      i = interior_limit
      abs_diff(plane[offset - 4 * stride].to_i32, plane[offset - 3 * stride].to_i32) <= i &&
        abs_diff(plane[offset - 3 * stride].to_i32, plane[offset - 2 * stride].to_i32) <= i &&
        abs_diff(plane[offset - 2 * stride].to_i32, plane[offset - stride].to_i32) <= i &&
        abs_diff(plane[offset + 3 * stride].to_i32, plane[offset + 2 * stride].to_i32) <= i &&
        abs_diff(plane[offset + 2 * stride].to_i32, plane[offset + stride].to_i32) <= i &&
        abs_diff(plane[offset + stride].to_i32, plane[offset].to_i32) <= i
    end

    private def self.filter_common(plane : Bytes, offset : Int32, stride : Int32,
                                   use_outer_taps : Bool) : Nil
      p1 = plane[offset - 2 * stride].to_i32
      p0 = plane[offset - stride].to_i32
      q0 = plane[offset].to_i32
      q1 = plane[offset + stride].to_i32

      a = 3 * (q0 - p0)
      a += saturate_int8(p1 - q1) if use_outer_taps
      a = saturate_int8(a)

      f1 = (a + 4 > 127 ? 127 : a + 4) >> 3
      f2 = (a + 3 > 127 ? 127 : a + 3) >> 3

      plane[offset - stride] = saturate_uint8(p0 + f2).to_u8
      plane[offset] = saturate_uint8(q0 - f1).to_u8

      unless use_outer_taps
        a = (f1 + 1) >> 1
        plane[offset - 2 * stride] = saturate_uint8(p1 + a).to_u8
        plane[offset + stride] = saturate_uint8(q1 - a).to_u8
      end
    end

    private def self.filter_mb_edge(plane : Bytes, offset : Int32, stride : Int32) : Nil
      p2 = plane[offset - 3 * stride].to_i32
      p1 = plane[offset - 2 * stride].to_i32
      p0 = plane[offset - stride].to_i32
      q0 = plane[offset].to_i32
      q1 = plane[offset + stride].to_i32
      q2 = plane[offset + 2 * stride].to_i32

      w = saturate_int8(saturate_int8(p1 - q1) + 3 * (q0 - p0))
      plane[offset - stride] = saturate_uint8(p0 + ((27 * w + 63) >> 7)).to_u8
      plane[offset] = saturate_uint8(q0 - ((27 * w + 63) >> 7)).to_u8
      plane[offset - 2 * stride] = saturate_uint8(p1 + ((18 * w + 63) >> 7)).to_u8
      plane[offset + stride] = saturate_uint8(q1 - ((18 * w + 63) >> 7)).to_u8
      plane[offset - 3 * stride] = saturate_uint8(p2 + ((9 * w + 63) >> 7)).to_u8
      plane[offset + 2 * stride] = saturate_uint8(q2 - ((9 * w + 63) >> 7)).to_u8
    end

    private def self.filter_mb_v_edge(plane : Bytes, offset : Int32, stride : Int32,
                                      count : Int32, edge_limit : Int32,
                                      interior_limit : Int32, hev : Int32) : Nil
      count.times do |i|
        pos = offset + i * stride
        if normal_threshold(plane, pos, 1, edge_limit, interior_limit)
          high_edge_variance(plane, pos, 1, hev) ? filter_common(plane, pos, 1, true) : filter_mb_edge(plane, pos, 1)
        end
      end
    end

    private def self.filter_subblock_v_edge(plane : Bytes, offset : Int32, stride : Int32,
                                            count : Int32, edge_limit : Int32,
                                            interior_limit : Int32, hev : Int32) : Nil
      count.times do |i|
        pos = offset + i * stride
        if normal_threshold(plane, pos, 1, edge_limit, interior_limit)
          filter_common(plane, pos, 1, high_edge_variance(plane, pos, 1, hev))
        end
      end
    end

    private def self.filter_mb_h_edge(plane : Bytes, offset : Int32, stride : Int32,
                                      count : Int32, edge_limit : Int32,
                                      interior_limit : Int32, hev : Int32) : Nil
      count.times do |i|
        pos = offset + i
        if normal_threshold(plane, pos, stride, edge_limit, interior_limit)
          high_edge_variance(plane, pos, stride, hev) ? filter_common(plane, pos, stride, true) : filter_mb_edge(plane, pos, stride)
        end
      end
    end

    private def self.filter_subblock_h_edge(plane : Bytes, offset : Int32, stride : Int32,
                                            count : Int32, edge_limit : Int32,
                                            interior_limit : Int32, hev : Int32) : Nil
      count.times do |i|
        pos = offset + i
        if normal_threshold(plane, pos, stride, edge_limit, interior_limit)
          filter_common(plane, pos, stride, high_edge_variance(plane, pos, stride, hev))
        end
      end
    end

    private def self.filter_v_edge_simple(plane : Bytes, offset : Int32, stride : Int32,
                                          count : Int32, limit : Int32) : Nil
      count.times do |i|
        pos = offset + i * stride
        filter_common(plane, pos, 1, true) if simple_threshold(plane, pos, 1, limit)
      end
    end

    private def self.filter_h_edge_simple(plane : Bytes, offset : Int32, stride : Int32,
                                          count : Int32, limit : Int32) : Nil
      count.times do |i|
        pos = offset + i
        filter_common(plane, pos, stride, true) if simple_threshold(plane, pos, stride, limit)
      end
    end

    private def self.saturate_int8(value : Int32) : Int32
      value.clamp(-128, 127)
    end

    private def self.saturate_uint8(value : Int32) : Int32
      value.clamp(0, 255)
    end
  end
end
