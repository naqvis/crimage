require "../spec_helper"

module CrImage::WEBP::VP8
  describe "VP8 Boolean Entropy Decoder" do
    # Reference bitstream: 0xAC 0x69 0xF0 0x35, decoded with the range-coder
    # algorithm from RFC 6386 §7.2 (independent fixed expectations).
    it "decodes unbiased booleans MSB-first" do
      data = [0xAC, 0x69, 0xF0, 0x35] of UInt8
      reader = BoolDecoder.new(data)

      bits = 16.times.map { reader.read_bool(128_u8) ? 1 : 0 }.to_a
      bits.should eq([1, 0, 1, 0, 1, 1, 0, 0, 1, 1, 0, 0, 0, 0, 1, 1])
    end

    it "applies the probability to the split threshold" do
      data = [0xAC, 0x69, 0xF0, 0x35] of UInt8
      reader = BoolDecoder.new(data)

      bits = 8.times.map { reader.read_bool(202_u8) ? 1 : 0 }.to_a
      bits.should eq([0, 1, 0, 0, 0, 0, 1, 0])
    end

    it "reads unsigned, signed and optional signed literals" do
      data = [0xAC, 0x69, 0xF0, 0x35] of UInt8
      reader = BoolDecoder.new(data)
      bits = 16.times.map { reader.read_bool(128_u8) ? 1 : 0 }.to_a

      # First 4 bits = 1010 (10), next 4 = 1100 (12), next 4 = 1100 (12),
      # final 4 = 0011 (3), followed by sign bit 0.
      reread = BoolDecoder.new(data)
      reread.read_uint(4).should eq(10)
      reread.read_uint(4).should eq(12)
      reread.read_int(4).should eq(12)      # 1100 = 12, sign bit = 0
      reread.read_maybe_int(3).should eq(0) # presence bit = 0
      bits[15].should eq(1)
    end

    it "walks tree probabilities using the node index divided by two" do
      data = [0xAC, 0x69, 0xF0, 0x35] of UInt8
      tree = [0, 2, -1, -2]
      probs = [128_u8, 128_u8]

      # First bool = 1 -> node 2; second bool = 0 -> leaf -1 -> symbol 1.
      BoolDecoder.new(data).read_tree(tree, probs).should eq(1)
    end
  end
end
