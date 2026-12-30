#include "st.h"

#include <cstdio>
#include <cstring>

#include "texpack_format.h"

std::optional<StTexture> LoadSt(const std::string& path, std::string* why) {
  auto fail = [&](const char* s) {
    if (why) *why = s;
    return std::nullopt;
  };
  std::FILE* f = std::fopen(path.c_str(), "rb");
  if (!f) return fail("cannot open");
  std::vector<uint8_t> d;
  uint8_t buf[65536];
  for (size_t n; (n = std::fread(buf, 1, sizeof buf, f)) > 0;) d.insert(d.end(), buf, buf + n);
  std::fclose(f);
  if (d.size() < 64) return fail("too short");
  uint32_t v[16];
  std::memcpy(v, d.data(), sizeof v);
  if (v[0] != 0x5453 || (v[1] != 3 && v[1] != 4)) return fail("not an ST file");
  StTexture t;
  t.w = v[3];
  t.h = v[4];
  if (!t.w || !t.h || t.w > 4096 || t.h > 4096) return fail("bad size");
  switch (v[2]) {
    case 0: t.cls = texpack::kBgra; break;
    case 3: t.cls = texpack::kDxt8; break;
    case 4: t.cls = texpack::kDxt16; break;
    default: return fail("unknown pixel format");
  }
  const uint64_t start = uint64_t(v[1] == 3 ? 0x94 : 0x104) + v[14];
  const uint64_t size = uint64_t(texpack::RowBytes(t.cls, t.w)) * texpack::Rows(t.cls, t.h);
  if (start + size > d.size()) return fail("truncated");
  t.data.assign(d.begin() + long(start), d.begin() + long(start + size));
  return t;
}

namespace {

void Color565(uint16_t c, int out[3]) {
  const int r = c >> 11, g = (c >> 5) & 63, b = c & 31;
  out[0] = r << 3 | r >> 2;
  out[1] = g << 2 | g >> 4;
  out[2] = b << 3 | b >> 2;
}

}  // namespace

std::vector<uint8_t> DecodeRgba(const StTexture& t) {
  std::vector<uint8_t> out(size_t(t.w) * t.h * 4);
  if (t.cls == texpack::kBgra) {
    for (size_t i = 0; i < out.size(); i += 4) {
      out[i] = t.data[i + 2];
      out[i + 1] = t.data[i + 1];
      out[i + 2] = t.data[i];
      out[i + 3] = t.data[i + 3];
    }
    return out;
  }
  const uint8_t* p = t.data.data();
  for (uint32_t by = 0; by < t.h; by += 4)
    for (uint32_t bx = 0; bx < t.w; bx += 4) {
      uint8_t alpha[16];
      std::memset(alpha, 255, sizeof alpha);
      if (t.cls == texpack::kDxt16) {  // DXT5
        int a[8] = {p[0], p[1]};
        for (int i = 2; i < 8; i++)
          a[i] = a[0] > a[1] ? ((8 - i) * a[0] + (i - 1) * a[1]) / 7
                 : i < 6     ? ((6 - i) * a[0] + (i - 1) * a[1]) / 5
                             : (i == 6 ? 0 : 255);
        uint64_t bits = 0;
        for (int i = 0; i < 6; i++) bits |= uint64_t(p[2 + i]) << (8 * i);
        for (int i = 0; i < 16; i++) alpha[i] = uint8_t(a[(bits >> (3 * i)) & 7]);
        p += 8;
      }
      const uint16_t c0 = uint16_t(p[0] | p[1] << 8), c1 = uint16_t(p[2] | p[3] << 8);
      int c[4][4] = {{0, 0, 0, 255}, {0, 0, 0, 255}, {0, 0, 0, 255}, {0, 0, 0, 255}};
      Color565(c0, c[0]);
      Color565(c1, c[1]);
      const bool four = t.cls == texpack::kDxt16 || c0 > c1;
      for (int k = 0; k < 3; k++) {
        c[2][k] = four ? (2 * c[0][k] + c[1][k]) / 3 : (c[0][k] + c[1][k]) / 2;
        c[3][k] = four ? (c[0][k] + 2 * c[1][k]) / 3 : 0;
      }
      if (!four) c[3][3] = 0;
      const uint32_t idx = uint32_t(p[4]) | uint32_t(p[5]) << 8 | uint32_t(p[6]) << 16 |
                           uint32_t(p[7]) << 24;
      p += 8;
      for (uint32_t i = 0; i < 16; i++) {
        const uint32_t x = bx + i % 4, y = by + i / 4;
        if (x >= t.w || y >= t.h) continue;
        const int* s = c[(idx >> (2 * i)) & 3];
        uint8_t* o = &out[(size_t(y) * t.w + x) * 4];
        o[0] = uint8_t(s[0]);
        o[1] = uint8_t(s[1]);
        o[2] = uint8_t(s[2]);
        o[3] = t.cls == texpack::kDxt16 ? alpha[i] : uint8_t(s[3]);
      }
    }
  return out;
}
