module CrImage::WEBP
  # VP8 lossy decoder for WebP (RFC 6386, WebP RIFF container specification).
  #
  # A lossy WebP image stores a single VP8 keyframe inside a `VP8 ` chunk,
  # optionally preceded by an `ALPH` chunk carrying the alpha plane. This
  # module implements:
  # - boolean entropy decoding and partition parsing
  # - frame header, segmentation, quantization and probability updates
  # - keyframe intra prediction (16x16, 4x4 subblock and chroma modes)
  # - token tree decoding, dequantization and 4x4 IDCT / Y2 WHT inversion
  # - normal and simple loop filtering
  # - Y'CbCr 4:2:0 fancy chroma upsampling and BT.601 limited-range NRGBA conversion
  module VP8
    MACROBLOCK_SIZE = 16
    BLOCK_SIZE      =  4
    MAX_PARTITIONS  =  8
    MAX_SEGMENTS    =  4
    BLOCK_TYPES     =  4
    COEFF_BANDS     =  8
    PREV_CONTEXTS   =  3
    ENTROPY_NODES   = 11

    # 16x16 and 8x8 luma/chroma prediction modes (RFC 6386 §11.2, §11.4).
    DC_PRED = 0
    V_PRED  = 1
    H_PRED  = 2
    TM_PRED = 3
    B_PRED  = 4

    # 4x4 subblock prediction modes (RFC 6386 §11.2).
    B_DC_PRED = 0
    B_TM_PRED = 1
    B_VE_PRED = 2
    B_HE_PRED = 3
    B_LD_PRED = 4
    B_RD_PRED = 5
    B_VR_PRED = 6
    B_VL_PRED = 7
    B_HD_PRED = 8
    B_HU_PRED = 9

    # Token types (RFC 6386 §13.2).
    ZERO_TOKEN  =  0
    ONE_TOKEN   =  1
    TWO_TOKEN   =  2
    THREE_TOKEN =  3
    FOUR_TOKEN  =  4
    CATEGORY1   =  5
    CATEGORY2   =  6
    CATEGORY3   =  7
    CATEGORY4   =  8
    CATEGORY5   =  9
    CATEGORY6   = 10
    EOB_TOKEN   = 11

    # Prediction trees; leaf entries are the negated mode index.
    KF_Y_MODE_TREE = [
      -B_PRED, 2,
      4, 6,
      -DC_PRED, -V_PRED,
      -H_PRED, -TM_PRED,
    ]
    UV_MODE_TREE = [
      -DC_PRED, 2,
      -V_PRED, 4,
      -H_PRED, -TM_PRED,
    ]
    B_MODE_TREE = [
      -B_DC_PRED, 2,
      -B_TM_PRED, 4,
      -B_VE_PRED, 6,
      8, 12,
      -B_HE_PRED, 10,
      -B_RD_PRED, -B_VR_PRED,
      -B_LD_PRED, 14,
      -B_VL_PRED, 16,
      -B_HD_PRED, -B_HU_PRED,
    ]

    # Minimum value and extra-bit count for each token category (RFC 6386 §13.2).
    EXTRABITS_MIN = [
      0, 1, 2, 3, 4, 5, 7, 11, 19, 35, 67, 0,
    ]
    EXTRABITS_LENGTH = [
      -1, 0, 0, 0, 0, 0, 1, 2, 3, 4, 10, -1,
    ]
    EXTRABITS_PROBS = [
      [0_u8],
      [0_u8],
      [0_u8],
      [0_u8],
      [0_u8],
      [159_u8],
      [145_u8, 165_u8],
      [140_u8, 148_u8, 173_u8],
      [135_u8, 140_u8, 155_u8, 176_u8],
      [130_u8, 134_u8, 141_u8, 157_u8, 180_u8],
      [129_u8, 130_u8, 133_u8, 140_u8, 153_u8, 177_u8,
       196_u8, 230_u8, 243_u8, 254_u8, 254_u8],
      [0_u8],
    ]

    # Per-macroblock state shared by mode decoding, reconstruction and the
    # loop filter.
    record MacroblockInfo,
      y_mode : Int32,
      uv_mode : Int32,
      b_modes : Array(Int32),
      segment_id : Int32,
      eob_nonzero : Bool

    def self.decode(io : IO, guard : DecompressionGuard::Guard? = nil) : CrImage::Image
      Decoder.new(io, guard).decode
    end

    def self.decode_config(io : IO) : CrImage::Config
      Decoder.new(io).decode_config
    end
  end
end

require "./vp8/*"
