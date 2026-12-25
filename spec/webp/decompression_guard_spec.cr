require "../spec_helper"

module CrImage::WEBP
  module GuardSpecHelpers
    def self.bytes(values : Array(UInt8)) : Bytes
      Bytes.new(values.size) { |i| values[i] }
    end
  end

  describe "WEBP Decompression Guard" do
    after_each do
      WEBP.decompression_config = nil
    end

    it "rejects VP8 lossy images whose expected output exceeds the configured size" do
      WEBP.decompression_config = DecompressionGuard::Config.new(
        max_decompressed_size: 100_000_i64
      )

      # 200x200 keyframe header (within InputValidation limits, 160KB decoded)
      header = GuardSpecHelpers.bytes([0x40, 0x00, 0x00, 0x9D, 0x01, 0x2A, 0xC7, 0x00, 0xC7, 0x00] of UInt8)
      body = Bytes.new(header.size + 2)
      header.size.times { |i| body[i] = header[i] }
      io = IO::Memory.new
      io.write("RIFF".to_slice)
      io.write_bytes((4 + 8 + body.size).to_u32, IO::ByteFormat::LittleEndian)
      io.write("WEBP".to_slice)
      io.write("VP8 ".to_slice)
      io.write_bytes(body.size.to_u32, IO::ByteFormat::LittleEndian)
      io.write(body)
      io.rewind

      expect_raises(MemoryError, /expected decompressed size.*exceeds limit/) do
        WEBP.read(io)
      end
    end

    it "rejects VP8L lossless images whose expected output exceeds the global limit" do
      # 16384x16384 -> 1GiB decoded, above the 500MB default guard limit
      header = GuardSpecHelpers.bytes([0x2F, 0xFF, 0xFF, 0xFF, 0x0F] of UInt8)
      io = IO::Memory.new
      io.write("RIFF".to_slice)
      io.write_bytes((4 + 8 + header.size).to_u32, IO::ByteFormat::LittleEndian)
      io.write("WEBP".to_slice)
      io.write("VP8L".to_slice)
      io.write_bytes(header.size.to_u32, IO::ByteFormat::LittleEndian)
      io.write(header)
      io.rewind

      expect_raises(MemoryError, /expected decompressed size.*exceeds limit/) do
        WEBP.read(io)
      end
    end

    it "raises FormatError when a VP8 bitstream partition is truncated" do
      # part0_size = 187, but only 2 bytes follow the uncompressed header
      header = GuardSpecHelpers.bytes([0x60, 0x17, 0x00, 0x9D, 0x01, 0x2A, 0x0F, 0x00, 0x0F, 0x00] of UInt8)
      body = Bytes.new(header.size + 2)
      header.size.times { |i| body[i] = header[i] }
      io = IO::Memory.new
      io.write("RIFF".to_slice)
      io.write_bytes((4 + 8 + body.size).to_u32, IO::ByteFormat::LittleEndian)
      io.write("WEBP".to_slice)
      io.write("VP8 ".to_slice)
      io.write_bytes(body.size.to_u32, IO::ByteFormat::LittleEndian)
      io.write(body)
      io.rewind

      expect_raises(FormatError, /truncated first partition|Unexpected EOF/) do
        WEBP.read(io)
      end
    end

    it "detects excessive expansion ratios including ALPH planes" do
      WEBP.decompression_config = DecompressionGuard::Config.strict
      expect_raises(MemoryError, /expansion ratio.*exceeds limit/) do
        WEBP.read("spec/testdata/webp/radial-gradient.lossy-with-alpha.webp")
      end
    end

    it "raises FormatError when a real lossy token partition is truncated" do
      data = File.read("spec/testdata/webp/blue-purple-pink.lossy.webp").to_slice
      chunk_len = data[16].to_u32 | (data[17].to_u32 << 8) |
                  (data[18].to_u32 << 16) | (data[19].to_u32 << 24)
      body = data[20, chunk_len - 30]

      io = IO::Memory.new
      io.write("RIFF".to_slice)
      io.write_bytes((4 + 8 + body.size + (body.size & 1)).to_u32, IO::ByteFormat::LittleEndian)
      io.write("WEBPVP8 ".to_slice)
      io.write_bytes(body.size.to_u32, IO::ByteFormat::LittleEndian)
      io.write(body)
      io.write_bytes(0_u8) if (body.size & 1) == 1
      io.rewind

      expect_raises(FormatError, /Unexpected EOF/) { WEBP.read(io) }
    end

    it "decodes valid lossy WebP images with a guard configured" do
      WEBP.decompression_config = DecompressionGuard::Config.strict
      img = WEBP.read("spec/testdata/webp/blue-purple-pink.lossy.webp")
      img.bounds.width.should eq(256)
      img.bounds.height.should eq(256)
    end
  end
end
