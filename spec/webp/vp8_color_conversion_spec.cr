require "../spec_helper"

module CrImage::WEBP::VP8
  describe "VP8 Y'CbCr to NRGBA Conversion" do
    it "upsamples 4:2:0 chroma with the separable 3:1 filter and edge clamping" do
      # 2x2 chroma plane: [0, 16; 32, 48], stretched to 4x4.
      plane = Bytes.new(4) { |i| ([0, 16, 32, 48] of UInt8)[i] }
      ColorConversion.upsample_chroma(plane, 0, 2, 4, 4).to_a.should eq([
        0, 4, 12, 16,
        8, 12, 20, 24,
        24, 28, 36, 40,
        32, 36, 44, 48,
      ])
    end

    it "matches libwebp fancy chroma upsampling on odd dimensions" do
      img = WEBP.read("spec/testdata/webp/odd-dimensions.lossy.webp")
      color = img.at(22, 16).as(CrImage::Color::NRGBA)
      color.r.should eq(246_u8)
      color.g.should eq(237_u8)
      color.b.should eq(85_u8)
    end
  end
end
