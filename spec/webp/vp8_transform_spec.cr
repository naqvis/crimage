require "../spec_helper"

module CrImage::WEBP::VP8
  describe "VP8 Inverse Transforms" do
    it "inverts a DC-only 4x4 Walsh-Hadamard block" do
      output = Array(Int32).new(16, 0)
      Transform.inverse_walsh([16] + Array(Int32).new(15, 0), output)
      output.should eq(Array(Int32).new(16, 2))
    end

    it "inverts the Y2 Walsh-Hadamard transform with mixed coefficients" do
      # Expected values derived from RFC 6386 §14.3 fixed-point butterfly.
      coeffs = [8, 0, 0, 0,
                0, 0, 0, 0,
                0, 0, 0, 0,
                8, 0, 0, 0]
      output = Array(Int32).new(16, 0)
      Transform.inverse_walsh(coeffs, output)
      output.should eq([2, 2, 2, 2,
                        0, 0, 0, 0,
                        2, 2, 2, 2,
                        0, 0, 0, 0])
    end

    it "adds a DC-only 4x4 inverse DCT residual to predicted pixels" do
      plane = Bytes.new(4 * 8, 100_u8)
      Transform.inverse_dct_add(plane, 0, 4, [8] + Array(Int32).new(15, 0))
      plane[0, 16].to_a.should eq(Array(UInt8).new(16, 101_u8))
    end

    it "clamps inverse DCT results to the 0..255 range" do
      plane = Bytes.new(4 * 8, 250_u8)
      Transform.inverse_dct_add(plane, 0, 4, [64] + Array(Int32).new(15, 0))
      plane[0, 16].to_a.should eq(Array(UInt8).new(16, 255_u8))
    end

    it "adds a horizontal-frequency 4x4 inverse DCT residual" do
      # Expected values derived from RFC 6386 §14.4 (coefficient 1 = 64).
      coeffs = [0, 64] + Array(Int32).new(14, 0)
      plane = Bytes.new(4 * 8, 100_u8)
      Transform.inverse_dct_add(plane, 0, 4, coeffs)
      plane[0, 4].to_a.should eq([110_u8, 104, 96, 90])
      plane[4, 4].to_a.should eq([110_u8, 104, 96, 90])
    end
  end
end
