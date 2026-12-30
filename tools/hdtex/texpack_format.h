// The upscaled texture pack: what tools/hdtex writes and the renderer reads
// (x86recomp, src/runtime/gfx/texture_pack.*; keep the two in step).
//
//   Header, texture data (each texture's mip levels, largest first, tightly
//   packed ASTC 6x6 blocks), then `count` Entry records sorted by key.
//
// A texture is known by what the game uploads: its size, D3D format and a
// hash of its top level's bytes. Little-endian, fixed-size fields.
#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace texpack {

constexpr uint32_t kMagic = 0x50545852;  // "RXTP"
constexpr uint32_t kVersion = 1;
constexpr uint32_t kBlock = 6;           // ASTC 6x6, 16 bytes a block

struct Header {
  uint32_t magic, version;
  uint64_t index_offset;
  uint32_t count, reserved;
};
struct Entry {
  uint64_t key;       // Hash() of the source's top level
  uint64_t offset;    // of the data, from the start of the file
  uint32_t size;      // all levels
  uint16_t src_w, src_h;
  uint16_t w, h;      // of the replacement's top level
  uint8_t src_class;  // SourceClass
  uint8_t levels;
  uint16_t reserved;
};
static_assert(sizeof(Header) == 24 && sizeof(Entry) == 32);

// The source's bytes: 32-bit BGRA, or 8- or 16-byte DXT blocks.
enum SourceClass : uint8_t { kBgra = 0, kDxt8 = 1, kDxt16 = 2 };

inline uint32_t RowBytes(uint8_t cls, uint32_t w) {
  return cls == kBgra ? w * 4 : (w + 3) / 4 * (cls == kDxt8 ? 8 : 16);
}
inline uint32_t Rows(uint8_t cls, uint32_t h) { return cls == kBgra ? h : (h + 3) / 4; }
inline uint32_t LevelBytes(uint32_t w, uint32_t h) {
  return (w + kBlock - 1) / kBlock * ((h + kBlock - 1) / kBlock) * 16;
}

inline uint64_t Mix(uint64_t h, uint64_t v) {
  h = (h ^ v) * 0x9E3779B97F4A7C15ull;
  return h ^ (h >> 32);
}
// Row by row, so a pitch wider than the row does not matter. Rows are whole
// multiples of 4 bytes. The unused byte of X8R8G8B8 is not told apart: the
// key is over the bytes as they are uploaded.
inline uint64_t Hash(const void* data, uint32_t pitch, uint8_t cls, uint32_t w, uint32_t h) {
  const uint32_t row = RowBytes(cls, w), rows = Rows(cls, h);
  uint64_t k = Mix(0xCBF29CE484222325ull, uint64_t(w) << 32 | h << 4 | cls);
  for (uint32_t y = 0; y < rows; y++) {
    const uint8_t* p = static_cast<const uint8_t*>(data) + size_t(y) * pitch;
    uint32_t x = 0;
    for (; x + 8 <= row; x += 8) {
      uint64_t v;
      std::memcpy(&v, p + x, 8);
      k = Mix(k, v);
    }
    if (x < row) {
      uint32_t v;
      std::memcpy(&v, p + x, 4);
      k = Mix(k, v);
    }
  }
  return k;
}

}  // namespace texpack
