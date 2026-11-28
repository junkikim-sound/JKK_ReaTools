// Standalone Windows worker. REAPER APIs and SQLite stay on the UI side.
#include <algorithm>
#include <atomic>
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <limits>
#include <map>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <mutex>
#include <vector>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#endif

namespace fs = std::filesystem;
using Bytes = std::vector<unsigned char>;
using Frame = std::int64_t;
constexpr double pi = 3.14159265358979323846;
constexpr double missing = std::numeric_limits<double>::quiet_NaN();

static std::uint64_t integer(const unsigned char* bytes, int length, bool big) {
    std::uint64_t value = 0;
    for (int i = 0; i < length; ++i)
        value = (value << 8) | bytes[big ? i : length - 1 - i];
    return value;
}

class Wave {
    struct Chunk { Frame offset, start, frames; };
    std::ifstream stream;
    std::vector<Chunk> chunks;
    Bytes buffer, resident;
    bool big = false;
    int tag = 0, bits = 0, stride = 0;
    Frame bytes = 0;

    void read(Frame offset, unsigned char* out, std::size_t length) {
        if (!resident.empty()) {
            std::memcpy(out, resident.data() + offset, length);
            return;
        }
        stream.seekg(offset);
        if (!stream.read(reinterpret_cast<char*>(out), length))
            throw std::runtime_error("Incomplete WAV read");
    }
    double sample(const unsigned char* b) const {
        const auto raw = integer(b, bits / 8, big);
        if (tag == 3) {
            if (bits == 32) {
                const auto bits32 = static_cast<std::uint32_t>(raw);
                float value;
                std::memcpy(&value, &bits32, sizeof(value));
                return std::isnan(value) ? 0 : std::clamp(value, -1.0f, 1.0f);
            }
            double value;
            std::memcpy(&value, &raw, sizeof(value));
            return std::isnan(value) ? 0 : std::clamp(value, -1.0, 1.0);
        }
        if (bits == 8) return (static_cast<int>(raw) - 128) / 128.0;
        const auto sign = std::uint64_t(1) << (bits - 1);
        return (static_cast<double>(raw) - (raw & sign ? 2.0 * sign : 0.0)) / sign;
    }
public:
    int rate = 0, channels = 0;
    Frame frames = 0;

    explicit Wave(const fs::path& path) : stream(path, std::ios::binary | std::ios::ate) {
        if (!stream || (bytes = stream.tellg()) < 12) throw std::runtime_error("Cannot open WAV");
        // A short effect is cheaper to read once than to seek between its
        // header, analysis windows, and three fingerprint samples.
        constexpr Frame resident_limit = 8 * 1024 * 1024;
        if (bytes <= resident_limit) {
            resident.resize(static_cast<std::size_t>(bytes));
            stream.seekg(0);
            if (!stream.read(reinterpret_cast<char*>(resident.data()), resident.size()))
                throw std::runtime_error("Incomplete WAV read");
        }
        unsigned char head[12];
        read(0, head, sizeof(head));
        const std::string riff(reinterpret_cast<char*>(head), 4);
        big = riff == "RIFX";
        if ((!big && riff != "RIFF" && riff != "RF64") || std::memcmp(head + 8, "WAVE", 4))
            throw std::runtime_error("Unsupported WAV container");
        std::uint64_t rf64_size = 0;
        std::vector<std::pair<Frame, Frame>> data;
        for (Frame offset = 12; offset <= bytes - 8;) {
            read(offset, head, 8);
            const std::string id(reinterpret_cast<char*>(head), 4);
            auto size = integer(head + 4, 4, big);
            offset += 8;
            if (id == "data" && size == 0xffffffff && rf64_size) size = rf64_size;
            if (size > static_cast<std::uint64_t>(bytes - offset))
                throw std::runtime_error("Truncated WAV chunk");
            if (id == "fmt " && size >= 16) {
                unsigned char fmt[40] = {};
                read(offset, fmt, static_cast<std::size_t>(std::min<std::uint64_t>(size, sizeof(fmt))));
                tag = static_cast<int>(integer(fmt, 2, big));
                if (tag == 0xfffe && size >= sizeof(fmt)) tag = static_cast<int>(integer(fmt + 24, 4, big));
                channels = static_cast<int>(integer(fmt + 2, 2, big));
                rate = static_cast<int>(integer(fmt + 4, 4, big));
                stride = static_cast<int>(integer(fmt + 12, 2, big));
                bits = static_cast<int>(integer(fmt + 14, 2, big));
            } else if (id == "ds64" && size >= 16) {
                unsigned char ds[16];
                read(offset, ds, sizeof(ds));
                rf64_size = integer(ds + 8, 8, false);
            } else if (id == "data") {
                data.emplace_back(offset, static_cast<Frame>(size));
            }
            offset += static_cast<Frame>(size + (size & 1));
        }
        const bool pcm = tag == 1 && (bits == 8 || bits == 16 || bits == 24 || bits == 32);
        const bool flt = tag == 3 && (bits == 32 || bits == 64);
        if ((!pcm && !flt) || channels < 1 || channels > 64 || rate < 1 || stride < channels * (bits / 8))
            throw std::runtime_error("Unsupported PCM encoding");
        for (const auto& entry : data) {
            const Frame count = entry.second / stride;
            if (count) chunks.push_back({entry.first, frames, count});
            frames += count;
        }
        if (!frames) throw std::runtime_error("WAV contains no frames");
    }

    double duration() const { return static_cast<double>(frames) / rate; }

    std::string signature() {
        std::uint32_t hash = 2166136261u;
        unsigned char b[4096];
        for (Frame offset : {Frame(0), std::max<Frame>(0, bytes / 2 - 2048), std::max<Frame>(0, bytes - 4096)}) {
            const auto length = static_cast<std::size_t>(std::min<Frame>(sizeof(b), bytes - offset));
            read(offset, b, length);
            for (std::size_t i = 0; i < length; ++i) hash = (hash ^ b[i]) * 16777619u;
        }
        std::ostringstream out;
        out << bytes << ':' << std::hex << std::setfill('0') << std::setw(8) << hash << ':';
        return out.str();
    }

    void window(Frame start, int count, int selected, std::vector<double>& out) {
        out.assign(static_cast<std::size_t>(count) * selected, 0);
        for (const auto& chunk : chunks) {
            const Frame first = std::max(start, chunk.start);
            const Frame end = std::min(start + count, chunk.start + chunk.frames);
            if (first >= end) continue;
            const auto offset = chunk.offset + (first - chunk.start) * stride;
            const unsigned char* data;
            if (!resident.empty()) data = resident.data() + offset;
            else {
                buffer.resize(static_cast<std::size_t>(end - first) * stride);
                read(offset, buffer.data(), buffer.size());
                data = buffer.data();
            }
            for (Frame frame = first; frame < end; ++frame) {
                const auto* ptr = data + (frame - first) * stride;
                for (int c = 0; c < selected; ++c)
                    out[static_cast<std::size_t>(c) * count + (frame - start)] = sample(ptr + c * (bits / 8));
            }
        }
    }
};

struct FFT {
    std::vector<unsigned> reversed;
    std::vector<double> hann;
    std::vector<std::complex<double>> twiddle, bins;
    double sum = 0;
    explicit FFT(unsigned n) : reversed(n), hann(n), twiddle(n / 2), bins(n) {
        for (unsigned i = 0; i < n; ++i) {
            reversed[i] = (reversed[i / 2] / 2) + ((i & 1) ? n / 2 : 0);
            hann[i] = .5 - .5 * std::cos(2 * pi * i / (n - 1));
            sum += hann[i];
            if (i < n / 2) twiddle[i] = std::polar(1.0, -2 * pi * i / n);
        }
    }
    void transform(const double* samples, int count, int start) {
        const unsigned n = static_cast<unsigned>(bins.size());
        for (unsigned i = 0; i < n; ++i) {
            const int at = start + static_cast<int>(i);
            bins[reversed[i]] = at >= 0 && at < count ? samples[at] * hann[i] : 0;
        }
        for (unsigned width = 2; width <= n; width *= 2) {
            const unsigned half = width / 2;
            const unsigned stride = n / width;
            for (unsigned block = 0; block < n; block += width)
                for (unsigned i = 0; i < half; ++i) {
                    const auto even = bins[block + i];
                    const auto odd = bins[block + half + i] * twiddle[i * stride];
                    bins[block + i] = even + odd;
                    bins[block + half + i] = even - odd;
                }
        }
    }
};

static FFT& plan(int size) {
    thread_local std::map<int, FFT> plans;
    return plans.try_emplace(size, size).first->second;
}

struct Result {
    bool success = false, sampled = false;
    std::uint32_t rate = 0, channels = 0, kind = 0, windows = 0;
    double duration = missing, centroid = missing, level = missing, peak = missing, onset = missing;
    std::string signature, payload;
};
struct Region { Frame pos; int count, pad; double weight; };
struct Candidate { Frame pos; double peak; };
struct Energy { double power, weight; Frame pos; bool onset; };

static std::vector<Region> regions(Wave& wav, int size, bool sampled, bool quick, std::vector<double>& pcm) {
    if (!sampled) {
        std::vector<Region> out = {{0, static_cast<int>(std::min<Frame>(size / 2, wav.frames)), size / 2, 1}};
        for (Frame i = size / 2; i < wav.frames; i += size)
            out.push_back({i, static_cast<int>(std::min<Frame>(size, wav.frames - i)), -1, 1});
        return out;
    }
    const Frame cells = (wav.frames + size - 1) / size;
    if (quick) {
        const int count = static_cast<int>(std::min<Frame>(cells, 6));
        std::vector<Region> out;
        for (int i = 0; i < count; ++i) {
            const Frame start = (i * (cells - 1) / std::max(1, count - 1)) * size;
            out.push_back({start, static_cast<int>(std::min<Frame>(size, wav.frames - start)), -1,
                static_cast<double>(cells) / count});
        }
        return out;
    }
    const int probes = static_cast<int>(std::min<Frame>(cells, 24));
    std::vector<Candidate> candidates;
    double max_peak = 0;
    for (int i = 0; i < probes; ++i) {
        const Frame pos = (i * (cells - 1) / std::max(1, probes - 1)) * size;
        wav.window(pos, static_cast<int>(std::min<Frame>(2048, wav.frames - pos)), wav.channels, pcm);
        double peak = 0;
        for (double v : pcm) peak = std::max(peak, std::abs(v));
        max_peak = std::max(max_peak, peak);
        candidates.push_back({pos, peak});
    }
    std::vector<Candidate> groups[4];
    for (const auto& c : candidates) if (c.pos > 0) {
        const auto v = c.peak;
        groups[v == 0 ? 3 : v >= max_peak * .65 ? 0 : v >= max_peak * .2 ? 1 : v >= max_peak * .03 ? 2 : 3].push_back(c);
    }
    int counts[] = {5, 3, 2, 1};
    int remaining = 11;
    for (int i = 0; i < 4; ++i) { counts[i] = std::min(counts[i], static_cast<int>(groups[i].size())); remaining -= counts[i]; }
    for (int i = 0; i < 4; ++i) {
        const int extra = std::min(remaining, static_cast<int>(groups[i].size()) - counts[i]);
        counts[i] += extra; remaining -= extra;
    }
    auto region = [&](Frame pos, double weight) {
        return Region{pos, static_cast<int>(std::min<Frame>(size, wav.frames - pos)), -1, weight};
    };
    std::vector<Region> out = {region(0, 1)};
    for (int i = 0; i < 4; ++i) {
        auto& group = groups[i];
        int count = counts[i];
        if (!count) continue;
        if (i == 0) {
            const auto highest = std::max_element(group.begin(), group.end(),
                [](const auto& a, const auto& b) { return a.peak < b.peak; });
            out.push_back(region(highest->pos, count == 1 ? static_cast<double>(group.size()) : 1));
            group.erase(highest);
            --count;
        }
        for (int j = 0; j < count; ++j) {
            const auto at = static_cast<std::size_t>((j + .5) * group.size() / count);
            out.push_back(region(group[at].pos, static_cast<double>(group.size()) / count));
        }
    }
    std::sort(out.begin(), out.end(), [](const Region& a, const Region& b) { return a.pos < b.pos; });
    return out;
}

struct Band { double power = 0, moment = 0, weight = 0; };
static void spectrum(const Wave& wav, const std::vector<double>& pcm, int count, int start, int size,
                     double weight, bool low, Band& band) {
    const double hz = static_cast<double>(wav.rate) / size;
    const int first = std::max(1, static_cast<int>(std::ceil((low ? 40 : 500) / hz)));
    const int end = std::min(size / 2, low ? static_cast<int>(std::ceil(500 / hz)) - 1 : static_cast<int>(16000 / hz));
    auto& fft = plan(size);
    double power = 0, moment = 0;
    for (int c = 0; c < wav.channels; ++c) {
        fft.transform(pcm.data() + c * count, count, start);
        for (int i = first; i <= end; ++i) {
            const double p = std::norm(fft.bins[i]) * (i == size / 2 ? .5 : 1);
            power += p;
            moment += p * (i * hz);
        }
    }
    const double scale = weight / (size * (3.0 * (size - 1) / 8));
    band.power += power * scale;
    band.moment += moment * scale;
    band.weight += weight;
}

static double db(double value) { return 20 * std::log10(std::max(1e-12, value)); }

static void character(Wave& wav, Result& result, bool quick) {
    const bool sampled = wav.duration() > 6;
    int high = 128;
    while (high < wav.rate / 25.0 && high < 8192) high *= 2;
    const int low = std::min(32768, high * 4);
    const Frame env_size = std::max<Frame>(1, static_cast<Frame>(wav.rate * .002));
    std::vector<double> pcm;
    const auto windows = regions(wav, low, sampled, quick, pcm);
    std::vector<Energy> env;
    Band bottom, top;
    double peak = 0, power = 0, max_power = 0;
    Frame samples = 0;
    for (const auto& region : windows) {
        wav.window(region.pos, region.count, wav.channels, pcm);
        for (int i = 0; i < region.count; ++i) {
            double channel_power = 0;
            for (int c = 0; c < wav.channels; ++c) {
                const double v = pcm[c * region.count + i];
                peak = std::max(peak, std::abs(v));
                channel_power += v * v;
            }
            power += channel_power / wav.channels;
            ++samples;
            const Frame index = region.pos + i + 1;
            if (index % env_size == 0 || index == wav.frames || (sampled && i + 1 == region.count)) {
                const double mean = power / samples;
                env.push_back({mean, region.weight, index - samples, !sampled || region.pos == 0});
                max_power = std::max(max_power, mean);
                power = 0; samples = 0;
            }
        }
        for (int start = -high / 2; start < region.count; start += high) {
            const int covered = std::min(region.count, start + high) - std::max(0, start);
            spectrum(wav, pcm, region.count, start, high, region.weight * covered, false, top);
        }
        const int pad = region.pad >= 0 ? region.pad : (low - region.count) / 2;
        spectrum(wav, pcm, region.count, -pad, low, region.weight * region.count, true, bottom);
    }
    const double gate = std::max(1e-20, max_power * 1e-5);
    double sum = 0, count = 0, all = 0, island_peak = 0, last_power = 0;
    Frame first = -1, last = -1;
    bool oneshot = true;
    const Frame gap = static_cast<Frame>(std::ceil(.25 * wav.rate));
    for (const auto& e : env) {
        all += e.weight;
        if (e.power <= gate) continue;
        if (!std::isfinite(result.onset) && e.onset) result.onset = static_cast<double>(e.pos) / wav.rate;
        sum += e.power * e.weight; count += e.weight;
        if (sampled) continue;
        if (last < 0 || e.pos - last > gap) {
            if (last >= 0 && last_power >= std::max(gate * 4, island_peak * .04)) oneshot = false;
            first = e.pos; island_peak = 0;
        }
        island_peak = std::max(island_peak, e.power);
        last = e.pos; last_power = e.power;
        if (last - first > 15LL * wav.rate) oneshot = false;
    }
    if (count) {
        result.level = db(std::sqrt(sum / count));
        const double lw = std::max(1.0, bottom.weight), hw = std::max(1.0, top.weight);
        const double overall = bottom.power / lw + top.power / hw;
        if (overall > 1e-20) result.centroid = (bottom.moment / lw + top.moment / hw) / overall;
    }
    if (!sampled) {
        result.peak = db(peak);
        if (last >= 0) {
            if (oneshot && last_power < std::max(gate * 4, island_peak * .04)) result.kind = 1;
            else if (wav.duration() > 5 && count / std::max(1.0, all) > .8) result.kind = 2;
        }
    }
    result.sampled = sampled;
    result.windows = static_cast<std::uint32_t>(windows.size());
}

struct Options { std::uint32_t mode, columns, rows, size, count; };
struct Request { fs::path path; double duration; };

static void spectrogram(Wave& wav, const Request& request, const Options& opts, Result& result) {
    struct Range { int first, last, bin; double fraction; bool narrow; };
    const double max_hz = std::min(20000.0, wav.rate * .5), min_hz = 25;
    if (max_hz <= min_hz) throw std::runtime_error("Invalid spectrogram sample rate");
    const int size = static_cast<int>(opts.size), channels = std::min(8, wav.channels);
    const int selected = std::min(2, channels);
    auto& fft = plan(size);
    const double end = request.duration > 0 ? std::min(request.duration, wav.duration()) : wav.duration();
    std::vector<Range> ranges;
    for (unsigned i = 0; i < opts.rows; ++i) {
        const double a = min_hz * std::pow(max_hz / min_hz, static_cast<double>(i) / opts.rows);
        const double b = min_hz * std::pow(max_hz / min_hz, static_cast<double>(i + 1) / opts.rows);
        const int first = std::max(1, static_cast<int>(std::floor(a * size / wav.rate)));
        const int last = std::min(size / 2, static_cast<int>(std::ceil(b * size / wav.rate)));
        const double center = std::sqrt(a * b) * size / wav.rate;
        const int bin = static_cast<int>(std::floor(center));
        ranges.push_back({first, std::max(first, last), bin, center - bin, (b - a) * size / wav.rate < 1.5});
    }
    std::vector<double> pcm, magnitudes[2];
    for (auto& m : magnitudes) m.resize(size / 2 + 1);
    const double hop = end / opts.columns;
    const auto window_start = [&](unsigned column) {
        return static_cast<Frame>(std::floor((column + .5) * hop * wav.rate)) - size / 2;
    };
    const Frame first_window = window_start(0);
    const Frame span = window_start(opts.columns - 1) + size - first_window;
    const bool shared_pcm = hop * wav.rate <= size && span <= 2 * 1024 * 1024 / channels;
    const int stride = shared_pcm ? static_cast<int>(span) : size;
    // Short effects need many overlapping FFT windows. Decode their union
    // once, with the same centering and zero-padding as independent reads.
    if (shared_pcm) wav.window(first_window, stride, channels, pcm);
    result.payload.reserve(opts.columns * opts.rows);
    for (unsigned i = 0; i < opts.columns; ++i) {
        const Frame start = window_start(i);
        if (!shared_pcm) wav.window(start, size, channels, pcm);
        const auto* column_pcm = pcm.data() + (shared_pcm ? start - first_window : 0);
        int order[2] = {0, 0};
        double strongest = -1, second = -1;
        for (int c = 0; c < channels; ++c) {
            const auto* samples = column_pcm + c * stride;
            double energy = 0;
            for (int j = 0; j < size; j += 8) energy += samples[j] * samples[j];
            if (energy > strongest) {
                second = strongest; order[1] = order[0];
                strongest = energy; order[0] = c;
            } else if (energy > second) {
                second = energy; order[1] = c;
            }
        }
        for (int c = 0; c < selected; ++c) {
            fft.transform(column_pcm + order[c] * stride, size, 0);
            for (int j = 0; j <= size / 2; ++j) magnitudes[c][j] = std::abs(fft.bins[j]);
        }
        for (const auto& range : ranges) {
            double max_value = 0, at_center = 0;
            for (int c = 0; c < selected; ++c) {
                const auto& m = magnitudes[c];
                for (int j = range.first; j <= range.last; ++j) max_value = std::max(max_value, m[j]);
                const double a = m[range.bin], b = m[std::min(size / 2, range.bin + 1)];
                at_center = std::max(at_center, a + (b - a) * range.fraction);
            }
            const double mag = range.narrow ? at_center * .8 + max_value * .2 : max_value;
            const double level = 20 * std::log10(std::max(1e-9, mag / std::max(1e-12, fft.sum * .5)));
            result.payload.push_back(static_cast<char>(std::floor(std::clamp((level + 84) / 72, 0.0, 1.0) * 255 + .5)));
        }
    }
    result.duration = end;
}

template<typename T> static void get(std::istream& stream, T& value) {
    if (!stream.read(reinterpret_cast<char*>(&value), sizeof(value))) throw std::runtime_error("Invalid request");
}
template<typename T> static void put(std::ostream& stream, T value) { stream.write(reinterpret_cast<const char*>(&value), sizeof(value)); }
static void put_string(std::ostream& stream, const std::string& value) {
    put(stream, static_cast<std::uint32_t>(value.size()));
    stream.write(value.data(), value.size());
}

static int run(const fs::path& input, const fs::path& output, int workers) {
    Options opts{};
    std::vector<Request> requests;
    {
        std::ifstream file(input, std::ios::binary);
        char magic[8];
        if (!file.read(magic, 8) || std::memcmp(magic, "JKKAW01\n", 8)) return 2;
        get(file, opts);
        if (opts.mode < 1 || opts.mode > 3 || opts.count < 1 || opts.count > 256) return 2;
        if (opts.mode == 2 && (opts.columns < 48 || opts.columns > 512 || opts.rows < 24 || opts.rows > 192 ||
                              opts.size < 256 || opts.size > 8192 || (opts.size & (opts.size - 1)))) return 2;
        for (unsigned i = 0; i < opts.count; ++i) {
            std::uint32_t length;
            get(file, length);
            if (!length || length > 32768) return 2;
            std::string path(length, '\0');
            if (!file.read(path.data(), length)) return 2;
            double duration;
            get(file, duration);
            requests.push_back({fs::u8path(path), duration});
        }
    }
    auto cancel = input;
    cancel += ".cancel";
    const auto cancelled = [&] {
        std::error_code error;
        return !fs::exists(input, error) || fs::exists(cancel, error);
    };
    std::vector<Result> results(requests.size());
    std::atomic<std::size_t> next{0};
    auto progress = output;
    progress += ".progress";
    std::mutex progress_mutex;
    const auto work = [&] {
        for (;;) {
            const auto index = next++;
            if (index >= requests.size()) return;
            if (cancelled()) return;
            auto& result = results[index];
            const auto& request = requests[index];
            try {
                const auto size = fs::file_size(request.path);
                const auto mtime = fs::last_write_time(request.path);
                Wave wav(request.path);
                result.signature = wav.signature();
                result.rate = wav.rate;
                result.channels = wav.channels;
                result.duration = wav.duration();
                if (opts.mode == 2) spectrogram(wav, request, opts, result);
                else character(wav, result, opts.mode == 3);
                result.success = size == fs::file_size(request.path) && mtime == fs::last_write_time(request.path)
                    && result.signature == wav.signature();
            } catch (...) { result.success = false; }
            if (opts.mode != 2 && result.success) {
                std::lock_guard<std::mutex> lock(progress_mutex);
                if (!cancelled()) {
                    // One byte for each successfully analyzed file, in completion order.
                    std::ofstream file(progress, std::ios::binary | std::ios::app);
                    file.put('+');
                }
            }
        }
    };
    std::vector<std::thread> pool;
    workers = std::min(workers, static_cast<int>(requests.size()));
    try {
        for (int i = 1; i < workers; ++i) pool.emplace_back(work);
    } catch (...) { /* Existing threads and the caller can finish the batch. */ }
    work();
    for (auto& worker : pool) worker.join();
    if (cancelled()) {
        std::error_code error;
        fs::remove(progress, error);
        fs::remove(input, error);
        fs::remove(cancel, error);
        return 0;
    }
    auto tmp = output;
    tmp += ".tmp";
    {
        std::ofstream file(tmp, std::ios::binary);
        file.write("JKKAR01\n", 8);
        put(file, opts.count);
        for (const auto& r : results) {
            put(file, static_cast<std::uint8_t>(r.success));
            if (!r.success) continue;
            put(file, r.rate); put(file, r.channels); put(file, r.windows);
            put(file, static_cast<std::uint8_t>(r.sampled));
            put(file, static_cast<std::uint8_t>(r.kind));
            for (double v : {r.duration, r.centroid, r.level, r.peak, r.onset}) put(file, v);
            put_string(file, r.signature);
            put_string(file, r.payload);
        }
        file.close();
        if (!file) { fs::remove(tmp); return 3; }
    }
    if (cancelled()) { fs::remove(tmp); return 0; }
    fs::rename(tmp, output);
    if (cancelled()) fs::remove(output);
    return 0;
}

#ifdef _WIN32
int wmain(int argc, wchar_t** argv) {
    SetPriorityClass(GetCurrentProcess(), BELOW_NORMAL_PRIORITY_CLASS);
    if (argc != 4) return 2;
    int code = 2;
    try { code = run(argv[1], argv[2], std::clamp(_wtoi(argv[3]), 1, 8)); }
    catch (...) { }
    std::error_code error;
    if (code && fs::exists(argv[1], error)) {
        auto failure = fs::path(argv[2]);
        failure += ".error";
        std::ofstream(failure) << code;
    }
    return code;
}
#else
int main(int argc, char** argv) {
    if (argc != 4) return 2;
    try { return run(argv[1], argv[2], std::clamp(std::stoi(argv[3]), 1, 8)); }
    catch (...) { return 2; }
}
#endif
