require "../spec_helper"

module CrImage::WEBP
  module VP8SpecHelpers
    # Reference pixel values from libwebp's default `dwebp` decoder (fancy chroma upsampling); RGB has
    # 1-unit tolerance for allowed Y'CbCr-to-RGB rounding, alpha is exact.
    def self.assert_pixels(img : CrImage::Image, expected) : Nil
      expected.each do |(x, y), (r, g, b, a)|
        color = img.at(x, y).as(CrImage::Color::NRGBA)
        color.r.to_i32.should be_close(r, 1)
        color.g.to_i32.should be_close(g, 1)
        color.b.to_i32.should be_close(b, 1)
        color.a.should eq(a)
      end
    end

    def self.vp8_chunk(body : Indexable(UInt8)) : Bytes
      bytes = Bytes.new(body.size) { |i| body[i] }
      io = IO::Memory.new
      io.write("RIFF".to_slice)
      io.write_bytes((4 + 8 + bytes.size).to_u32, IO::ByteFormat::LittleEndian)
      io.write("WEBP".to_slice)
      io.write("VP8 ".to_slice)
      io.write_bytes(bytes.size.to_u32, IO::ByteFormat::LittleEndian)
      io.write(bytes)
      io.to_slice
    end

    # Valid minimal header prefix: keyframe tag with part0_size=10, sync code,
    # width=16, height=16.
    def self.valid_header : Array(UInt8)
      [0x40, 0x00, 0x00, 0x9D, 0x01, 0x2A, 0x0F, 0x00, 0x0F, 0x00] of UInt8
    end
  end

  describe "VP8 Lossy Decoder" do
    it "decodes a lossy VP8 WebP image with expected dimensions and pixels" do
      img = WEBP.read("spec/testdata/webp/blue-purple-pink.lossy.webp")
      img.bounds.width.should eq(256)
      img.bounds.height.should eq(256)

      VP8SpecHelpers.assert_pixels(img, {
        {0, 0}     => {102, 99, 255, 255},
        {128, 128} => {179, 73, 205, 255},
        {255, 255} => {253, 49, 157, 255},
        {255, 0}   => {250, 51, 157, 255},
        {16, 16}   => {108, 97, 247, 255},
        {17, 31}   => {108, 97, 249, 255},
      })
    end

    it "decodes odd dimensions with partial edge macroblocks" do
      img = WEBP.read("spec/testdata/webp/odd-dimensions.lossy.webp")
      img.bounds.width.should eq(23)
      img.bounds.height.should eq(17)

      VP8SpecHelpers.assert_pixels(img, {
        {0, 0}   => {8, 5, 0, 255},
        {11, 8}  => {122, 123, 91, 255},
        {22, 16} => {246, 237, 85, 255},
        {15, 14} => {168, 211, 208, 255},
      })
    end

    it "decodes multiple token partitions" do
      img = WEBP.read("spec/testdata/webp/multi-partition.lossy.webp")
      img.bounds.width.should eq(512)
      img.bounds.height.should eq(384)

      VP8SpecHelpers.assert_pixels(img, {
        {0, 0}     => {132, 221, 0, 255},
        {256, 192} => {185, 69, 192, 255},
        {511, 383} => {28, 88, 125, 255},
        {383, 200} => {79, 29, 71, 255},
      })
    end

    it "decodes VP8X/ALPH lossy images with VP8L-compressed alpha" do
      img = WEBP.read("spec/testdata/webp/radial-gradient.lossy-with-alpha.webp")
      img.bounds.width.should eq(200)
      img.bounds.height.should eq(200)

      VP8SpecHelpers.assert_pixels(img, {
        {0, 0}     => {240, 240, 240, 128},
        {100, 100} => {253, 215, 107, 255},
        {199, 199} => {240, 240, 240, 128},
        {180, 100} => {243, 241, 239, 255},
        {160, 100} => {63, 55, 23, 255},
      })
    end

    it "decodes VP8X/ALPH lossy images with uncompressed alpha" do
      img = WEBP.read("spec/testdata/webp/alpha-uncompressed.lossy.webp")
      img.bounds.width.should eq(32)
      img.bounds.height.should eq(24)

      VP8SpecHelpers.assert_pixels(img, {
        {0, 0}   => {20, 13, 15, 0},
        {1, 0}   => {17, 7, 10, 8},
        {0, 1}   => {16, 14, 12, 3},
        {31, 23} => {217, 203, 94, 61},
        {16, 12} => {111, 107, 49, 164},
      })
    end

    it "reads lossy VP8 config without decoding pixels" do
      config = WEBP.read_config("spec/testdata/webp/blue-purple-pink.lossy.webp")
      config.width.should eq(256)
      config.height.should eq(256)
      config.color_model.should eq(CrImage::Color.ycbcr_model)
    end

    it "reads lossy VP8 config from an IO stream" do
      File.open("spec/testdata/webp/odd-dimensions.lossy.webp") do |file|
        config = WEBP.read_config(file)
        config.width.should eq(23)
        config.height.should eq(17)
      end
    end

    it "works through the generic CrImage.read API" do
      img = CrImage.read("spec/testdata/webp/alpha-uncompressed.lossy.webp")
      img.bounds.width.should eq(32)
      img.bounds.height.should eq(24)
      img.at(16, 12).as(CrImage::Color::NRGBA).a.should eq(164_u8)
    end
  end

  describe "VP8 Lossy Error Handling" do
    it "raises FormatError for an interframe VP8 bitstream" do
      header = VP8SpecHelpers.valid_header.dup
      header[0] = 0x41_u8 # key_frame bit = 1
      io = IO::Memory.new(VP8SpecHelpers.vp8_chunk(header))
      expect_raises(FormatError, /not a keyframe/) { WEBP.read(io) }
    end

    it "raises FormatError for an invalid keyframe sync code" do
      header = VP8SpecHelpers.valid_header.dup
      header[3] = 0x00_u8
      io = IO::Memory.new(VP8SpecHelpers.vp8_chunk(header))
      expect_raises(FormatError, /sync code/) { WEBP.read(io) }
    end

    it "raises FormatError for a truncated VP8 frame header" do
      io = IO::Memory.new(VP8SpecHelpers.vp8_chunk([0x40, 0x00] of UInt8))
      expect_raises(FormatError, /Invalid VP8 frame/) { WEBP.read(io) }
    end

    it "raises FormatError for zero VP8 frame dimensions" do
      header = VP8SpecHelpers.valid_header.dup
      header[6] = 0_u8
      header[8] = 0_u8
      io = IO::Memory.new(VP8SpecHelpers.vp8_chunk(header))
      expect_raises(FormatError, /Invalid VP8 frame dimensions/) { WEBP.read(io) }
    end

    it "raises FormatError for reserved colorspace bits" do
      header = VP8SpecHelpers.valid_header.dup
      body = Bytes.new(header.size + 2)
      header.size.times { |i| body[i] = header[i] }
      body[header.size] = 0x80_u8 # first color_space bit = 1
      io = IO::Memory.new(VP8SpecHelpers.vp8_chunk(body))
      expect_raises(FormatError, /reserved bits/) { WEBP.read(io) }
    end
  end
end
