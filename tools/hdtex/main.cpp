// hdtex: the game's textures, upscaled into the pack the renderer reads.
//
//   hdtex build --game DIR --runner realesrgan-ncnn-vulkan --models DIR
//               --out FILE [--model NAME] [--max-size N] [--limit N] [--jobs N]
//   hdtex info FILE
//   hdtex unpack FILE --to DIR [--limit N]   (PNGs, to look at)
//   hdtex keys --game DIR        (each texture's key, for matching a log)
//
// Every .st file is decoded, upscaled 4x by the Real-ESRGAN runner (colour
// and transparency apart), corrected against the original (below), and
// stored as ASTC 6x6 with a full set of mip levels. Work is saved batch by
// batch: started again after a stop, it goes on where it was.
//
// Progress goes to stdout as "progress <done> <total>" lines.
#include <astcenc.h>
#include <dirent.h>
#include <fcntl.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <unordered_set>
#include <vector>

#include "png.h"
#include "st.h"
#include "texpack_format.h"

extern char** environ;
namespace fs = std::filesystem;

namespace {

constexpr uint32_t kScale = 4;
constexpr uint32_t kPad = 8;       // context around a texture, in its pixels
constexpr uint32_t kMinSide = 32;  // smaller ones (ramps, dots) gain nothing
constexpr float kDetail = 0.85f;   // how much of what the model lost comes back

std::atomic<pid_t> g_child{0};
std::atomic<bool> g_stop{false};
void OnSignal(int) {
  g_stop = true;
  if (pid_t p = g_child) kill(p, SIGTERM);
}

struct Options {
  std::string game, runner, models, model = "realesr-general-x4v3", out;
  uint32_t max_size = 2048, limit = 0, jobs = 0;
};

[[noreturn]] void Die(const std::string& s) {
  std::fprintf(stderr, "hdtex: %s\n", s.c_str());
  std::exit(1);
}

template <class F>
void Parallel(size_t n, uint32_t jobs, F f) {
  std::atomic<size_t> next{0};
  std::vector<std::thread> t;
  for (uint32_t j = 0; j < std::min<size_t>(jobs, n); j++)
    t.emplace_back([&, j] {
      for (size_t i; (i = next++) < n;) f(i, j);
    });
  for (auto& x : t) x.join();
}

std::vector<std::string> Files(const std::string& game) {
  const fs::path root = fs::path(game) / "engine";
  std::vector<std::string> out;
  std::error_code ec;
  for (fs::recursive_directory_iterator it(root, ec), end; !ec && it != end; it.increment(ec)) {
    std::string e = it->path().extension().string();
    std::transform(e.begin(), e.end(), e.begin(), ::tolower);
    if (e == ".st" && it->is_regular_file()) out.push_back(it->path().string());
  }
  if (ec) Die("reading " + root.string() + ": " + ec.message());
  std::sort(out.begin(), out.end());
  return out;
}

// ---- pixels: planes of floats, one per channel ------------------------------------------

struct Plane {
  uint32_t w = 0, h = 0;
  std::vector<float> v;
  Plane() = default;
  Plane(uint32_t w, uint32_t h) : w(w), h(h), v(size_t(w) * h) {}
  float& At(uint32_t x, uint32_t y) { return v[size_t(y) * w + x]; }
  float At(uint32_t x, uint32_t y) const { return v[size_t(y) * w + x]; }
};

Plane Box(const Plane& s, uint32_t k) {  // k x k averages
  Plane d(std::max(1u, s.w / k), std::max(1u, s.h / k));
  for (uint32_t y = 0; y < d.h; y++)
    for (uint32_t x = 0; x < d.w; x++) {
      float a = 0;
      uint32_t n = 0;
      for (uint32_t j = y * k; j < std::min(s.h, (y + 1) * k); j++)
        for (uint32_t i = x * k; i < std::min(s.w, (x + 1) * k); i++) a += s.At(i, j), n++;
      d.At(x, y) = a / float(n);
    }
  return d;
}

uint32_t Coord(int i, uint32_t n, bool wrap) {
  const int m = int(n);
  return uint32_t(wrap ? ((i % m) + m) % m : std::clamp(i, 0, m - 1));
}

// Catmull-Rom, s.w * k x s.h * k.
Plane Bicubic(const Plane& s, uint32_t k, bool wrap_x, bool wrap_y) {
  std::vector<std::array<float, 4>> wt(k);
  for (uint32_t i = 0; i < k; i++) {
    float t = (float(i) + 0.5f) / float(k) - 0.5f;
    if (t < 0) t += 1;
    const float t2 = t * t, t3 = t2 * t;
    wt[i] = {-0.5f * t3 + t2 - 0.5f * t, 1.5f * t3 - 2.5f * t2 + 1, -1.5f * t3 + 2 * t2 + 0.5f * t,
             0.5f * t3 - 0.5f * t2};
  }
  auto base = [&](uint32_t d) { return int(d / k) - (d % k < (k + 1) / 2 && (float(d % k) + 0.5f) / float(k) < 0.5f ? 1 : 0); };
  Plane m(s.w * k, s.h), d(s.w * k, s.h * k);
  for (uint32_t x = 0; x < m.w; x++) {
    const auto& c = wt[x % k];
    uint32_t i[4];
    for (int j = 0; j < 4; j++) i[j] = Coord(base(x) - 1 + j, s.w, wrap_x);
    for (uint32_t y = 0; y < s.h; y++)
      m.At(x, y) = c[0] * s.At(i[0], y) + c[1] * s.At(i[1], y) + c[2] * s.At(i[2], y) + c[3] * s.At(i[3], y);
  }
  for (uint32_t y = 0; y < d.h; y++) {
    const auto& c = wt[y % k];
    const float* r[4];
    for (int j = 0; j < 4; j++) r[j] = &m.v[size_t(Coord(base(y) - 1 + j, s.h, wrap_y)) * m.w];
    float* o = &d.v[size_t(y) * d.w];
    for (uint32_t x = 0; x < d.w; x++) o[x] = c[0] * r[0][x] + c[1] * r[1][x] + c[2] * r[2][x] + c[3] * r[3][x];
  }
  return d;
}

// ---- one texture --------------------------------------------------------------------------

struct Job {
  std::string path;
  uint64_t key = 0;
  uint32_t w = 0, h = 0;
  uint8_t cls = 0;
  std::vector<uint8_t> rgba;
  bool color = false, alpha = false;    // which halves the model does
  bool wrap_x = false, wrap_y = false;  // tiles: its context is its other side
  uint8_t flat[4] = {};                 // the value of a constant channel set
  std::vector<uint8_t> out;             // the pack's bytes
  texpack::Entry entry{};
};

// The opposite edges continue each other, so the texture is one that repeats.
bool Tiles(const Job& j, bool x_axis) {
  const uint32_t n = x_axis ? j.h : j.w, m = x_axis ? j.w : j.h;
  auto px = [&](uint32_t a, uint32_t i) {
    return &j.rgba[(x_axis ? size_t(i) * j.w + a : size_t(a) * j.w + i) * 4];
  };
  double across = 0, inside = 0;
  for (uint32_t i = 0; i < n; i++)
    for (int k = 0; k < 4; k++) {
      across += std::abs(int(px(0, i)[k]) - int(px(m - 1, i)[k]));
      inside += std::abs(int(px(0, i)[k]) - int(px(1, i)[k])) +
                std::abs(int(px(m - 2, i)[k]) - int(px(m - 1, i)[k]));
    }
  return across <= inside + 2.0 * n * 4;  // no bigger a step than next to it
}

void Prepare(Job& j) {
  bool same = true, a_same = true;
  for (size_t i = 0; i < j.rgba.size(); i += 4) {
    same &= !std::memcmp(&j.rgba[i], &j.rgba[0], 3);
    a_same &= j.rgba[i + 3] == j.rgba[3];
  }
  std::memcpy(j.flat, j.rgba.data(), 4);
  j.color = !same;
  j.alpha = !a_same;
  j.wrap_x = Tiles(j, true);
  j.wrap_y = Tiles(j, false);
}

bool WriteInput(const Job& j, bool alpha, const std::string& path) {
  const uint32_t w = j.w + 2 * kPad, h = j.h + 2 * kPad;
  std::vector<uint8_t> px(size_t(w) * h * 3);
  for (uint32_t y = 0; y < h; y++)
    for (uint32_t x = 0; x < w; x++) {
      const uint8_t* s = &j.rgba[(size_t(Coord(int(y) - int(kPad), j.h, j.wrap_y)) * j.w +
                                  Coord(int(x) - int(kPad), j.w, j.wrap_x)) * 4];
      for (int k = 0; k < 3; k++) px[(size_t(y) * w + x) * 3 + k] = s[alpha ? 3 : k];
    }
  return WritePng(path, px.data(), w, h);
}

// A 3 x 3 average (edges as the texture repeats or not).
Plane Blur(const Plane& s, bool wrap_x, bool wrap_y) {
  Plane d(s.w, s.h);
  for (uint32_t y = 0; y < s.h; y++)
    for (uint32_t x = 0; x < s.w; x++) {
      float a = 0;
      for (int j = -1; j <= 1; j++)
        for (int i = -1; i <= 1; i++)
          a += s.At(Coord(int(x) + i, s.w, wrap_x), Coord(int(y) + j, s.h, wrap_y));
      d.At(x, y) = a / 9;
    }
  return d;
}

// The model's picture of a channel, made to agree with the original where
// it should. What the original has on top of the shrunk result is of two
// kinds: a drifted level (its smooth part), always put back; and detail,
// which is grain the model took for noise where the result is smooth, but
// only the original's stairs and block noise next to an edge the model
// drew cleanly. So detail comes back the less, the more goes on there.
Plane Correct(const Job& j, int channel, const std::vector<uint8_t>& png, uint32_t pw, float detail) {
  Plane hd(j.w * kScale, j.h * kScale), src(j.w, j.h);
  for (uint32_t y = 0; y < hd.h; y++)
    for (uint32_t x = 0; x < hd.w; x++) {
      const uint8_t* p = &png[(size_t(y + kPad * kScale) * pw + x + kPad * kScale) * 3];
      hd.At(x, y) = channel == 3 ? (p[0] + p[1] + p[2]) / 3.0f : float(p[channel]);
    }
  for (size_t i = 0; i < src.v.size(); i++) src.v[i] = float(j.rgba[i * 4 + size_t(channel)]);
  const Plane low = Box(hd, kScale);
  Plane diff(j.w, j.h), sq = low;
  for (size_t i = 0; i < diff.v.size(); i++) diff.v[i] = src.v[i] - low.v[i];
  for (float& v : sq.v) v *= v;
  const Plane level = Blur(Blur(diff, j.wrap_x, j.wrap_y), j.wrap_x, j.wrap_y);
  const Plane mean = Blur(low, j.wrap_x, j.wrap_y), mean_sq = Blur(sq, j.wrap_x, j.wrap_y);
  constexpr float kQuiet = 6.0f * 6.0f;  // variance of a "smooth" 3 x 3 area
  for (size_t i = 0; i < diff.v.size(); i++) {
    const float var = std::max(0.0f, mean_sq.v[i] - mean.v[i] * mean.v[i]);
    diff.v[i] = level.v[i] + (diff.v[i] - level.v[i]) * detail * kQuiet / (kQuiet + var);
  }
  const Plane add = Bicubic(diff, kScale, j.wrap_x, j.wrap_y);
  for (size_t i = 0; i < hd.v.size(); i++) hd.v[i] = std::clamp(hd.v[i] + add.v[i], 0.0f, 255.0f);
  return hd;
}

// Empty on success.
std::string Finish(Job& j, const std::string& color_png, const std::string& alpha_png,
                   uint32_t max_size, astcenc_context* ctx) {
  Plane ch[4];
  const uint32_t pw = (j.w + 2 * kPad) * kScale, ph = (j.h + 2 * kPad) * kScale;
  for (int half = 0; half < 2; half++) {
    const bool alpha = half == 1;
    if (!(alpha ? j.alpha : j.color)) continue;
    uint32_t w, h;
    const std::string& path = alpha ? alpha_png : color_png;
    const std::vector<uint8_t> png = ReadPng(path, &w, &h);
    if (png.empty() || w != pw || h != ph) return "the upscaler left no usable " + path;
    if (alpha)
      ch[3] = Correct(j, 3, png, pw, 1.0f);
    else
      for (int k = 0; k < 3; k++) ch[k] = Correct(j, k, png, pw, kDetail);
  }
  uint32_t shrink = 1;
  while (std::max(j.w, j.h) * kScale / shrink > max_size && shrink < kScale) shrink *= 2;
  uint32_t w = j.w * kScale / shrink, h = j.h * kScale / shrink;
  for (int k = 0; k < 4; k++) {
    if (ch[k].v.empty()) {
      ch[k] = Plane(w, h);
      std::fill(ch[k].v.begin(), ch[k].v.end(), float(j.flat[k]));
    } else if (shrink > 1) {
      ch[k] = Box(ch[k], shrink);
    }
  }
  j.entry = {};
  j.entry.key = j.key;
  j.entry.src_w = uint16_t(j.w);
  j.entry.src_h = uint16_t(j.h);
  j.entry.src_class = j.cls;
  j.entry.w = uint16_t(w);
  j.entry.h = uint16_t(h);
  for (;;) {
    std::vector<uint8_t> px(size_t(w) * h * 4);
    for (int k = 0; k < 4; k++)
      for (size_t i = 0; i < ch[k].v.size(); i++) px[i * 4 + size_t(k)] = uint8_t(ch[k].v[i] + 0.5f);
    void* slice = px.data();
    astcenc_image img{w, h, 1, ASTCENC_TYPE_U8, &slice};
    const astcenc_swizzle sw{ASTCENC_SWZ_R, ASTCENC_SWZ_G, ASTCENC_SWZ_B, ASTCENC_SWZ_A};
    const size_t at = j.out.size();
    j.out.resize(at + texpack::LevelBytes(w, h));
    const astcenc_error e = astcenc_compress_image(ctx, &img, &sw, &j.out[at], j.out.size() - at, 0);
    astcenc_compress_reset(ctx);
    if (e != ASTCENC_SUCCESS) return astcenc_get_error_string(e);
    j.entry.levels++;
    if (w == 1 && h == 1) break;
    const uint32_t nw = std::max(1u, w / 2), nh = std::max(1u, h / 2);
    for (Plane& p : ch) {
      Plane n(nw, nh);
      for (uint32_t y = 0; y < nh; y++)
        for (uint32_t x = 0; x < nw; x++) {
          const uint32_t x0 = w > 1 ? x * 2 : 0, x1 = w > 1 ? x0 + 1 : 0;
          const uint32_t y0 = h > 1 ? y * 2 : 0, y1 = h > 1 ? y0 + 1 : 0;
          n.At(x, y) = (p.At(x0, y0) + p.At(x1, y0) + p.At(x0, y1) + p.At(x1, y1)) / 4;
        }
      p = std::move(n);
    }
    w = nw;
    h = nh;
  }
  j.entry.size = uint32_t(j.out.size());
  return "";
}

// ---- the runner ---------------------------------------------------------------------------

// Empty on success.
std::string RunUpscaler(const Options& o, const std::string& in, const std::string& out) {
  const std::string log = out + ".log";
  std::vector<std::string> a = {o.runner, "-i", in, "-o", out, "-n", o.model, "-s", "4", "-f", "png",
                                "-m", o.models, "-j", "2:2:4"};
  std::vector<char*> argv;
  for (auto& s : a) argv.push_back(s.data());
  argv.push_back(nullptr);
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_addopen(&fa, 1, log.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
  posix_spawn_file_actions_adddup2(&fa, 1, 2);
  pid_t pid;
  const int e = posix_spawn(&pid, o.runner.c_str(), &fa, nullptr, argv.data(), environ);
  posix_spawn_file_actions_destroy(&fa);
  if (e) return "cannot start " + o.runner + ": " + std::strerror(e);
  g_child = pid;
  if (g_stop) kill(pid, SIGTERM);
  int st = 0;
  while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
  g_child = 0;
  if (g_stop) return "stopped";
  if (!WIFEXITED(st) || WEXITSTATUS(st)) return "the upscaler failed; see " + log;
  return "";
}

// ---- the pack -----------------------------------------------------------------------------

// While it is made: <out>.part (header and data) and <out>.part.idx (the
// entries of finished batches). An entry counts only once it is in the
// index, which is written after its data has reached the disk.
struct Pack {
  std::string path;
  int fd = -1, idx = -1;
  uint64_t end = sizeof(texpack::Header);
  std::vector<texpack::Entry> entries;

  void Open(const std::string& out) {
    path = out;
    fd = open((out + ".part").c_str(), O_RDWR | O_CREAT, 0644);
    idx = open((out + ".part.idx").c_str(), O_RDWR | O_CREAT, 0644);
    if (fd < 0 || idx < 0) Die("cannot write " + out + ".part: " + std::strerror(errno));
    struct stat sd, si;
    fstat(fd, &sd);
    fstat(idx, &si);
    entries.resize(size_t(si.st_size) / sizeof(texpack::Entry));
    const ssize_t want = ssize_t(entries.size() * sizeof(texpack::Entry));
    if (pread(idx, entries.data(), size_t(want), 0) != want) entries.clear();
    for (const auto& e : entries)
      if (e.offset + e.size > uint64_t(sd.st_size)) {
        entries.clear();  // the two do not belong together: start over
        break;
      }
    for (const auto& e : entries) end = std::max(end, e.offset + e.size);
    if (ftruncate(idx, off_t(entries.size() * sizeof(texpack::Entry))) || ftruncate(fd, off_t(end)))
      Die("cannot write the pack");
  }
  void Write(int f, const void* p, size_t n, uint64_t at) {
    for (size_t done = 0; done < n;) {
      const ssize_t r = pwrite(f, static_cast<const char*>(p) + done, n - done, off_t(at + done));
      if (r <= 0) Die(std::string("writing the pack: ") + std::strerror(errno));
      done += size_t(r);
    }
  }
  void Add(std::vector<Job>& jobs) {
    const size_t first = entries.size();
    for (Job& j : jobs) {
      if (j.out.empty()) continue;
      j.entry.offset = end;
      Write(fd, j.out.data(), j.out.size(), end);
      end += j.out.size();
      entries.push_back(j.entry);
    }
    fsync(fd);
    Write(idx, &entries[first], (entries.size() - first) * sizeof(texpack::Entry),
          first * sizeof(texpack::Entry));
    fsync(idx);
  }
  void Close() {
    std::sort(entries.begin(), entries.end(), [](auto& a, auto& b) { return a.key < b.key; });
    texpack::Header h{texpack::kMagic, texpack::kVersion, (end + 15) & ~15ull,
                      uint32_t(entries.size()), 0};
    Write(fd, entries.data(), entries.size() * sizeof(texpack::Entry), h.index_offset);
    Write(fd, &h, sizeof h, 0);
    if (fsync(fd) || close(fd) || rename((path + ".part").c_str(), path.c_str()))
      Die("cannot finish " + path);
    close(idx);
    unlink((path + ".part.idx").c_str());
  }
};

int Build(const Options& o) {
  const std::vector<std::string> files = Files(o.game);
  if (files.empty()) Die("no textures (.st) below " + o.game + "/engine");
  Pack pack;
  pack.Open(o.out);
  std::unordered_set<uint64_t> done;
  for (const auto& e : pack.entries) done.insert(e.key);

  // What there is to do: each distinct texture once.
  std::vector<Job> all(files.size());
  Parallel(files.size(), o.jobs, [&](size_t i, uint32_t) {
    std::string why;
    auto t = LoadSt(files[i], &why);
    if (!t) return std::fprintf(stderr, "hdtex: %s: %s\n", files[i].c_str(), why.c_str()), void();
    if (std::min(t->w, t->h) < kMinSide || std::max(t->w, t->h) >= o.max_size) return;
    all[i].path = files[i];
    all[i].w = t->w;
    all[i].h = t->h;
    all[i].cls = t->cls;
    all[i].key = texpack::Hash(t->data.data(), texpack::RowBytes(t->cls, t->w), t->cls, t->w, t->h);
  });
  std::vector<Job> todo;
  std::unordered_set<uint64_t> seen;
  for (Job& j : all)
    if (!j.path.empty() && seen.insert(j.key).second && !done.count(j.key)) todo.push_back(std::move(j));
  if (o.limit && todo.size() > o.limit) todo.resize(o.limit);
  const size_t total = todo.size() + pack.entries.size();
  size_t finished = pack.entries.size(), plain = 0;
  std::printf("progress %zu %zu\n", finished, total);
  std::fflush(stdout);

  astcenc_config cfg{};
  if (astcenc_config_init(ASTCENC_PRF_LDR, texpack::kBlock, texpack::kBlock, 1, ASTCENC_PRE_FAST, 0,
                          &cfg) != ASTCENC_SUCCESS)
    Die("astcenc_config_init");
  std::vector<astcenc_context*> ctx(o.jobs);  // the first owns the tables they share
  for (auto& c : ctx)
    if (astcenc_context_alloc(&c == &ctx[0] ? &cfg : nullptr, 1, &c, &c == &ctx[0] ? nullptr : ctx[0]) !=
        ASTCENC_SUCCESS)
      Die("astcenc_context_alloc");

  const std::string tmp = o.out + ".tmp";
  std::error_code ec;
  constexpr size_t kBatchPixels = 12u << 20;  // of input: about 0.6 GB of PNGs out
  std::thread writer;                         // finishes one batch while the GPU does the next
  std::string failed;                         // set by it, with bad_batch after
  std::atomic<bool> bad_batch{false};
  auto dir = [&](size_t n, const char* s) { return tmp + "/" + std::to_string(n % 2) + s; };
  size_t batch_no = 0;
  for (size_t at = 0; at < todo.size() && !bad_batch && !g_stop; batch_no++) {
    size_t to = at, px = 0;
    while (to < todo.size() && (to == at || px < kBatchPixels) && to - at < 400)
      px += size_t(todo[to].w) * todo[to].h, to++;
    auto batch = std::make_shared<std::vector<Job>>(std::make_move_iterator(todo.begin() + long(at)),
                                                    std::make_move_iterator(todo.begin() + long(to)));
    at = to;
    const std::string in = dir(batch_no, "-in"), out = dir(batch_no, "-out");
    if (writer.joinable() && batch_no >= 2) writer.join();  // its folder is this one's
    fs::remove_all(in, ec);
    fs::remove_all(out, ec);
    fs::create_directories(in, ec);
    fs::create_directories(out, ec);
    if (ec) Die("cannot create " + in);
    std::atomic<size_t> inputs{0}, bad{0};
    Parallel(batch->size(), o.jobs, [&](size_t i, uint32_t) {
      Job& j = (*batch)[i];
      std::string why;
      auto t = LoadSt(j.path, &why);
      if (!t) return void(bad++);
      j.rgba = DecodeRgba(*t);
      Prepare(j);
      const std::string n = in + "/" + std::to_string(i);
      if (j.color && (inputs++, !WriteInput(j, false, n + "c.png"))) bad++;
      if (j.alpha && (inputs++, !WriteInput(j, true, n + "a.png"))) bad++;
    });
    if (bad) Die("cannot write the upscaler's input to " + in);
    std::string err;
    if (inputs) err = RunUpscaler(o, in, out);
    if (writer.joinable()) writer.join();
    if (bad_batch) break;
    if (!err.empty()) {
      failed = err;
      break;
    }
    writer = std::thread([&, batch, in, out] {
      std::mutex mu;
      Parallel(batch->size(), o.jobs, [&](size_t i, uint32_t w) {
        Job& j = (*batch)[i];
        if (!j.color && !j.alpha) return;  // one colour: nothing to add
        const std::string n = out + "/" + std::to_string(i);
        const std::string e = Finish(j, n + "c.png", n + "a.png", o.max_size, ctx[w]);
        if (!e.empty()) {
          std::lock_guard<std::mutex> l(mu);
          failed = j.path + ": " + e;
        }
        j.rgba.clear();
      });
      if (!failed.empty()) return void(bad_batch = true);
      for (const Job& j : *batch) plain += j.out.empty();
      pack.Add(*batch);
      finished += batch->size();
      std::printf("progress %zu %zu\n", finished, total);
      std::fflush(stdout);
      std::error_code e2;
      fs::remove_all(in, e2);
      fs::remove_all(out, e2);
    });
  }
  if (writer.joinable()) writer.join();
  for (size_t i = ctx.size(); i-- > 0;) astcenc_context_free(ctx[i]);
  if (g_stop) {
    fs::remove_all(tmp, ec);
    std::fprintf(stderr, "hdtex: stopped; run it again to go on\n");
    return 130;
  }
  if (!failed.empty()) Die(failed);
  fs::remove_all(tmp, ec);
  pack.Close();
  std::printf("done: %zu textures (%zu of one colour left as they are), %.2f GB\n",
              pack.entries.size(), plain, double(pack.end) / 1e9);
  return 0;
}

int Info(const std::string& path) {
  std::FILE* f = std::fopen(path.c_str(), "rb");
  texpack::Header h{};
  if (!f || std::fread(&h, sizeof h, 1, f) != 1 || h.magic != texpack::kMagic) Die("not a pack: " + path);
  std::vector<texpack::Entry> e(h.count);
  fseeko(f, off_t(h.index_offset), SEEK_SET);
  if (std::fread(e.data(), sizeof e[0], e.size(), f) != e.size()) Die("the pack is cut short");
  std::fclose(f);
  for (const auto& x : e)
    std::printf("%016llx %ux%u class %u -> %ux%u, %u levels, %u bytes\n", (unsigned long long)x.key,
                x.src_w, x.src_h, x.src_class, x.w, x.h, x.levels, x.size);
  std::printf("%u textures\n", h.count);
  return 0;
}

// The pack's textures (top levels) as PNGs, colour and transparency apart: for looking at.
int Unpack(const Options& o, const std::string& dir) {
  std::FILE* f = std::fopen(o.out.c_str(), "rb");
  texpack::Header h{};
  if (!f || std::fread(&h, sizeof h, 1, f) != 1 || h.magic != texpack::kMagic) Die("not a pack: " + o.out);
  std::vector<texpack::Entry> e(h.count);
  fseeko(f, off_t(h.index_offset), SEEK_SET);
  if (std::fread(e.data(), sizeof e[0], e.size(), f) != e.size()) Die("the pack is cut short");
  std::sort(e.begin(), e.end(), [](auto& a, auto& b) { return a.offset < b.offset; });
  if (o.limit && e.size() > o.limit) e.resize(o.limit);
  astcenc_config cfg{};
  astcenc_context* c = nullptr;
  if (astcenc_config_init(ASTCENC_PRF_LDR, texpack::kBlock, texpack::kBlock, 1, ASTCENC_PRE_FAST, 0, &cfg) ||
      astcenc_context_alloc(&cfg, 1, &c, nullptr))
    Die("astcenc");
  fs::create_directories(dir);
  for (const auto& x : e) {
    std::vector<uint8_t> d(texpack::LevelBytes(x.w, x.h)), px(size_t(x.w) * x.h * 4), rgb(size_t(x.w) * x.h * 3);
    fseeko(f, off_t(x.offset), SEEK_SET);
    if (std::fread(d.data(), 1, d.size(), f) != d.size()) Die("the pack is cut short");
    void* slice = px.data();
    astcenc_image img{x.w, x.h, 1, ASTCENC_TYPE_U8, &slice};
    const astcenc_swizzle sw{ASTCENC_SWZ_R, ASTCENC_SWZ_G, ASTCENC_SWZ_B, ASTCENC_SWZ_A};
    if (astcenc_decompress_image(c, d.data(), d.size(), &img, &sw, 0)) Die("decoding");
    astcenc_decompress_reset(c);
    char name[64];
    std::snprintf(name, sizeof name, "/%016llx", (unsigned long long)x.key);
    for (int a = 0; a < 2; a++) {
      for (size_t i = 0; i < px.size() / 4; i++)
        for (size_t k = 0; k < 3; k++) rgb[i * 3 + k] = px[i * 4 + (a ? 3 : k)];
      if (!WritePng(dir + name + (a ? "a.png" : "c.png"), rgb.data(), x.w, x.h)) Die("writing to " + dir);
    }
  }
  astcenc_context_free(c);
  std::fclose(f);
  return 0;
}

int Keys(const std::string& game) {
  for (const std::string& p : Files(game))
    if (auto t = LoadSt(p, nullptr))
      std::printf("%016llx %ux%u class %u %s\n",
                  (unsigned long long)texpack::Hash(t->data.data(), texpack::RowBytes(t->cls, t->w),
                                                    t->cls, t->w, t->h),
                  t->w, t->h, t->cls, p.c_str());
  return 0;
}

}  // namespace

int main(int argc, char** argv) {
  const std::string cmd = argc > 1 ? argv[1] : "";
  Options o;
  std::string to;
  for (int i = 2; i < argc; i++) {
    const std::string a = argv[i];
    if (a.rfind("--", 0) != 0) {
      o.out = a;
      continue;
    }
    if (i + 1 >= argc) Die("no value for " + a);
    const char* v = argv[++i];
    if (a == "--game") o.game = v;
    else if (a == "--runner") o.runner = v;
    else if (a == "--models") o.models = v;
    else if (a == "--model") o.model = v;
    else if (a == "--out") o.out = v;
    else if (a == "--max-size") o.max_size = uint32_t(std::atoi(v));
    else if (a == "--limit") o.limit = uint32_t(std::atoi(v));
    else if (a == "--to") to = v;
    else if (a == "--jobs") o.jobs = uint32_t(std::atoi(v));
    else Die("unknown option " + a);
  }
  if (!o.jobs) o.jobs = std::max(1u, std::thread::hardware_concurrency() * 3 / 4);
  std::signal(SIGINT, OnSignal);
  std::signal(SIGTERM, OnSignal);
  if (cmd == "build" && !o.game.empty() && !o.runner.empty() && !o.models.empty() && !o.out.empty())
    return Build(o);
  if (cmd == "info" && !o.out.empty()) return Info(o.out);
  if (cmd == "unpack" && !o.out.empty() && !to.empty()) return Unpack(o, to);
  if (cmd == "keys" && !o.game.empty()) return Keys(o.game);
  std::fprintf(stderr, "usage: hdtex build --game DIR --runner FILE --models DIR --out FILE\n"
                       "       hdtex info FILE | hdtex keys --game DIR\n");
  return 2;
}
