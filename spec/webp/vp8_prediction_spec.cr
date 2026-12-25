require "../spec_helper"

module CrImage::WEBP::VP8
  module PredictionSpecHelpers
    # 8x8 padded plane: above row = [10,20,..,80], left column = [5,15,..,75],
    # top-left corner = 0, prediction origin at (8, 8).
    def self.sample_plane : Bytes
      stride = 16
      plane = Bytes.new(stride * 16, 0_u8)
      corner = 8 * stride + 8
      8.times { |i| plane[corner - stride + i] = (10 * (i + 1)).to_u8 }
      8.times { |i| plane[corner + i * stride - 1] = (10 * i + 5).to_u8 }
      plane
    end

    def self.block4(plane : Bytes, stride : Int32, offset : Int32) : Array(UInt8)
      Array(UInt8).new(16) do |i|
        plane[offset + (i // 4) * stride + (i % 4)]
      end
    end
  end

  describe "VP8 Intra Prediction" do
    it "predicts a 4x4 DC subblock from the average of the top and left edges" do
      plane = PredictionSpecHelpers.sample_plane
      Prediction.predict(plane, 8 * 16 + 8, 16, 4, B_DC_PRED)
      PredictionSpecHelpers.block4(plane, 16, 8 * 16 + 8).should eq(Array(UInt8).new(16, 23_u8))
    end

    it "predicts a 4x4 true-motion subblock from top and left differences" do
      plane = PredictionSpecHelpers.sample_plane
      Prediction.predict(plane, 8 * 16 + 8, 16, 4, B_TM_PRED)
      PredictionSpecHelpers.block4(plane, 16, 8 * 16 + 8).should eq([
        15_u8, 25, 35, 45,
        25, 35, 45, 55,
        35, 45, 55, 65,
        45, 55, 65, 75,
      ])
    end

    it "predicts a 4x4 vertical-edge subblock using above-row smoothing" do
      plane = PredictionSpecHelpers.sample_plane
      Prediction.predict(plane, 8 * 16 + 8, 16, 4, B_VE_PRED)
      PredictionSpecHelpers.block4(plane, 16, 8 * 16 + 8).should eq([
        10_u8, 20, 30, 40,
        10, 20, 30, 40,
        10, 20, 30, 40,
        10, 20, 30, 40,
      ])
    end

    it "predicts a 4x4 horizontal-edge subblock using left-column smoothing" do
      plane = PredictionSpecHelpers.sample_plane
      Prediction.predict(plane, 8 * 16 + 8, 16, 4, B_HE_PRED)
      PredictionSpecHelpers.block4(plane, 16, 8 * 16 + 8).should eq([
        6_u8, 6, 6, 6,
        15, 15, 15, 15,
        25, 25, 25, 25,
        33, 33, 33, 33,
      ])
    end

    it "predicts a 16x16 vertical macroblock by copying the row above" do
      stride = 48
      plane = Bytes.new(stride * 32, 0_u8)
      origin = 16 * stride + 16
      16.times { |i| plane[origin - stride + i] = (i + 10).to_u8 }
      Prediction.predict(plane, origin, stride, 16, V_PRED)
      16.times do |row|
        plane[origin + row * stride, 16].to_a.should eq((10_u8..25_u8).to_a)
      end
    end

    it "rejects out-of-range prediction modes" do
      expect_raises(FormatError, /Invalid VP8 subblock mode/) do
        Prediction.predict(PredictionSpecHelpers.sample_plane, 8 * 16 + 8, 16, 4, 99)
      end
    end
  end
end
