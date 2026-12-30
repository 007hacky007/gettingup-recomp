#include "png.h"

#include <zlib.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace {
void Be32(std::vector<uint8_t>& o, uint32_t v) {
  for (int s = 24; s >= 0; s -= 8) o.push_back(uint8_t(v >> s));
}
uint32_t RdBe32(const uint8_t* p) {
  return uint32_t(p[0]) << 24 | uint32_t(p[1]) << 16 | uint32_t(p[2]) << 8 | p[3];
}
void Chunk(std::vector<uint8_t>& o, const char* type, const std::vector<uint8_t>& d) {
  Be32(o, uint32_t(d.size()));
  const size_t at = o.size();
  o.insert(o.end(), type, type + 4);
  o.insert(o.end(), d.begin(), d.end());
  Be32(o, uint32_t(crc32(0, o.data() + at, uInt(o.size() - at))));
}
const uint8_t kSig[8] = {0x89, 'P', 'N', 'G', 13, 10, 26, 10};
}  // namespace

bool WritePng(const std::string& path, const uint8_t* rgb, uint32_t w, uint32_t h) {
  std::vector<uint8_t> raw;
  raw.reserve((size_t(w) * 3 + 1) * h);
  for (uint32_t y = 0; y < h; y++) {
    raw.push_back(0);
    raw.insert(raw.end(), rgb + size_t(y) * w * 3, rgb + size_t(y + 1) * w * 3);
  }
  uLongf n = compressBound(uLong(raw.size()));
  std::vector<uint8_t> z(n);
  if (compress2(z.data(), &n, raw.data(), uLong(raw.size()), 1) != Z_OK) return false;
  z.resize(n);
  std::vector<uint8_t> o(kSig, kSig + 8), hd;
  Be32(hd, w);
  Be32(hd, h);
  hd.insert(hd.end(), {8, 2, 0, 0, 0});
  Chunk(o, "IHDR", hd);
  Chunk(o, "IDAT", z);
  Chunk(o, "IEND", {});
  std::FILE* f = std::fopen(path.c_str(), "wb");
  if (!f) return false;
  const bool ok = std::fwrite(o.data(), 1, o.size(), f) == o.size();
  return (std::fclose(f) == 0) && ok;
}

std::vector<uint8_t> ReadPng(const std::string& path, uint32_t* w, uint32_t* h) {
  std::vector<uint8_t> d;
  if (std::FILE* f = std::fopen(path.c_str(), "rb")) {
    uint8_t buf[65536];
    for (size_t n; (n = std::fread(buf, 1, sizeof buf, f)) > 0;) d.insert(d.end(), buf, buf + n);
    std::fclose(f);
  }
  if (d.size() < 33 || std::memcmp(d.data(), kSig, 8)) return {};
  std::vector<uint8_t> z;
  uint32_t ch = 0;
  *w = *h = 0;
  bool end = false;
  for (size_t p = 8; p + 12 <= d.size() && !end;) {
    const uint32_t n = RdBe32(&d[p]);
    if (n > d.size() - p - 12) return {};
    const uint8_t* b = &d[p + 8];
    if (!std::memcmp(&d[p + 4], "IHDR", 4) && n >= 13) {
      *w = RdBe32(b);
      *h = RdBe32(b + 4);
      ch = b[9] == 0 ? 1 : b[9] == 2 ? 3 : b[9] == 6 ? 4 : 0;
      if (b[8] != 8 || !ch || b[12]) return {};
    } else if (!std::memcmp(&d[p + 4], "IDAT", 4)) {
      z.insert(z.end(), b, b + n);
    } else if (!std::memcmp(&d[p + 4], "IEND", 4)) {
      end = true;
    }
    p += 12 + size_t(n);
  }
  if (!end || !ch || !*w || !*h || *w > 16384 || *h > 16384) return {};
  const size_t row = size_t(*w) * ch;
  std::vector<uint8_t> raw((row + 1) * *h);
  uLongf n = uLongf(raw.size());
  if (uncompress(raw.data(), &n, z.data(), uLong(z.size())) != Z_OK || n != raw.size()) return {};
  std::vector<uint8_t> prev(row), out(size_t(*w) * *h * 3);
  for (uint32_t y = 0; y < *h; y++) {
    uint8_t* r = &raw[(row + 1) * y];
    const uint8_t filter = *r++;
    for (size_t x = 0; x < row; x++) {
      const int a = x >= ch ? r[x - ch] : 0, b = prev[x], c = x >= ch ? prev[x - ch] : 0;
      int add = 0;
      switch (filter) {
        case 0: break;
        case 1: add = a; break;
        case 2: add = b; break;
        case 3: add = (a + b) / 2; break;
        case 4: {
          const int q = a + b - c, pa = std::abs(q - a), pb = std::abs(q - b), pc = std::abs(q - c);
          add = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
          break;
        }
        default: return {};
      }
      r[x] = uint8_t(r[x] + add);
    }
    std::memcpy(prev.data(), r, row);
    for (uint32_t x = 0; x < *w; x++)
      for (int k = 0; k < 3; k++) out[(size_t(y) * *w + x) * 3 + k] = r[x * ch + (ch == 1 ? 0 : k)];
  }
  return out;
}
