#pragma once
#include "RadialFit.h"
#include "RenderParams.h"
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <istream>

// Lumix and Leica RW2/RWL files carry the distortion correction the camera used for its own
// JPEG, framing included, in tag 0x0119. Layout and formula as documented by ExifTool:
// Ru = scale * (Rd + a*Rd^3 + b*Rd^5 + c*Rd^7), radii relative to the half diagonal.
namespace panasonic {
using Words = std::array<uint8_t, 32>;
inline uint16_t word(const Words &d, int i) { return uint16_t(d[2 * i] | d[2 * i + 1] << 8); }
inline uint32_t checksum(const Words &d, int start, int count, int step) {
    uint32_t sum = 0;
    for (int i = 0; i < count; i++)
        sum = (73 * sum + d[start + i * step]) % 0xffef;
    return sum;
}
inline bool valid(const Words &d) {
    return checksum(d, 4, 12, 1) == word(d, 1) && checksum(d, 16, 12, 1) == word(d, 14) &&
           checksum(d, 2, 14, 2) == word(d, 0) && checksum(d, 3, 14, 2) == word(d, 15);
}
// Fills only the geometry of p. Reads one directory and never trusts offsets or counts.
inline bool embedded(std::istream &file, RenderParams &p) {
    uint8_t head[8];
    if (!file.read((char *)head, 8) || std::memcmp(head, "IIU\0", 4))
        return false;
    file.seekg(head[4] | head[5] << 8 | head[6] << 16 | (std::streamoff)head[7] << 24);
    uint8_t n[2], e[12];
    if (!file.read((char *)n, 2))
        return false;
    const int count = n[0] | n[1] << 8;
    Words d{};
    bool found = false;
    for (int i = 0; i < count && i < 1024 && file.read((char *)e, 12); i++) {
        const uint32_t size = e[4] | e[5] << 8 | e[6] << 16 | (uint32_t)e[7] << 24;
        if ((e[0] | e[1] << 8) != 0x0119 || size != 32)
            continue;
        file.seekg(e[8] | e[9] << 8 | e[10] << 16 | (std::streamoff)e[11] << 24);
        found = bool(file.read((char *)d.data(), 32));
        break;
    }
    const bool applied = word(d, 7) & 0x0f;
    if (!found || !valid(d) || !applied)
        return false;
    auto value = [&](int i) { return (int16_t)word(d, i) / 32768.; };
    const double a = value(8), b = value(4), c = value(11), scale = 1 / (1 + value(5));
    if (a == 0 && b == 0 && c == 0)
        return false;
    // The file maps the recorded image to the corrected one. Rendering needs the reverse.
    double last = -1;
    for (int i = 0; i <= 110; i++) {
        const double r = i * .01, q = r * r, u = scale * r * (1 + q * (a + q * (b + q * c)));
        if (!(u > last))
            return false;
        last = u;
    }
    auto source = [&](double u) {
        double lo = 0, hi = 1.1;
        for (int i = 0; i < 48; i++) {
            const double r = (lo + hi) / 2, q = r * r;
            (scale * r * (1 + q * (a + q * (b + q * c))) < u ? lo : hi) = r;
        }
        return (lo + hi) / 2;
    };
    if (last < 1)
        return false;
    auto k = fitRadial<3>(128, [&](int i) {
        const double u = i / 128.;
        return std::pair<double, double>{u * u, source(u) / u * scale - 1};
    });
    for (int i = 1; i <= 100; i++) {
        const double u = i * .01, q = u * u;
        const double fitted = u / scale * (1 + q * (k[0] + q * (k[1] + q * k[2])));
        if (!(std::abs(fitted - source(u)) < 5e-4))
            return false;
    }
    p.distortionModel = 0;
    p.kr3 = 1 / scale;
    p.kr2 = k[0] / scale;
    p.kr1 = k[1] / scale;
    p.kr0 = k[2] / scale;
    p.enableLens = 1;
    return true;
}
} // namespace panasonic
