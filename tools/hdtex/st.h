// The game's texture files (.st): a header, then the mip levels, the top one
// first. Layout found from the files and checked against what the running
// game uploads. Every field is a little-endian uint32_t:
//   0 "ST", 4 version (3 or 4), 8 format (0 BGRA, 3 DXT1, 4 DXT5),
//   12 width, 16 height, 40 mip levels, 56 alignment A.
// The data starts A bytes after the fixed header (0x94 bytes in version 3,
// 0x104 in version 4).
#pragma once
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

struct StTexture {
  uint32_t w = 0, h = 0;
  uint8_t cls = 0;            // texpack::SourceClass
  std::vector<uint8_t> data;  // the top level
};

// Empty if the file is not a texture this understands; `why` says why not.
std::optional<StTexture> LoadSt(const std::string& path, std::string* why);
// RGBA, w * h * 4 bytes.
std::vector<uint8_t> DecodeRgba(const StTexture& t);
