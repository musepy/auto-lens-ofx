#pragma once
#include "RenderParams.h"
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>

// Plain TIFF SubIFD tags in little-endian Sony ARW files. Never follow
// arbitrary IFD chains or allocate based on a file-supplied length.
namespace sony {
struct Entry {
    uint16_t tag, type;
    uint32_t count, value;
};
static_assert(sizeof(Entry) == 12);
using Samples = std::array<int16_t, 17>;
inline bool entry(std::istream &file, uint32_t offset, uint16_t tag, Entry &value) {
    file.clear();
    file.seekg(offset);
    uint16_t count;
    if (!file.read((char *)&count, 2) || count > 1024)
        return false;
    for (int i = 0; i < count; i++) {
        if (!file.read((char *)&value, sizeof value))
            return false;
        if (value.tag == tag)
            return true;
    }
    return false;
}
inline bool samples(std::istream &file, uint32_t offset, uint16_t tag, Samples &data) {
    Entry e;
    if (!entry(file, offset, tag, e) || e.type != 8 || e.count != 17)
        return false;
    file.seekg(e.value);
    return file.read((char *)data.data(), sizeof data) && data[0] >= 6 && data[0] <= 16;
}
// Fit radial powers r^2 ... r^(2N) with unit gain at the optical center.
template <int N> std::array<double, N> fit(const Samples &s, bool exposure) {
    double a[N][N + 1] = {};
    for (int i = 1; i <= s[0]; i++) {
        double x = std::pow((i - .5) / (s[0] - 1), 2);
        double y = exposure ? std::exp2(.5 * std::expm1(std::log(2.) * s[i] / 8192.)) - 1 : s[i] / 16384.;
        for (int j = 0; j < N; j++) {
            for (int k = 0; k < N; k++)
                a[j][k] += std::pow(x, j + k + 2);
            a[j][N] += y * std::pow(x, j + 1);
        }
    }
    std::array<double, N> result{};
    for (int i = 0; i < N; i++) {
        double pivot = a[i][i];
        for (int k = i; k <= N; k++)
            a[i][k] /= pivot;
        for (int j = 0; j < N; j++)
            if (i != j) {
                double scale = a[j][i];
                for (int k = i; k <= N; k++)
                    a[j][k] -= scale * a[i][k];
            }
    }
    for (int i = 0; i < N; i++)
        result[i] = a[i][N];
    return result;
}
inline bool embedded(std::istream &file, RenderParams &p) {
    uint32_t magic, root;
    Entry sub;
    if (!file.read((char *)&magic, 4) || magic != 0x002a4949 || !file.read((char *)&root, 4) ||
        !entry(file, root, 330, sub) || sub.type != 4 || sub.count != 1)
        return false;
    Samples d{}, v{};
    if (!samples(file, sub.value, 0x7037, d) || !samples(file, sub.value, 0x7032, v) || d[0] != v[0])
        return false;
    auto k = fit<3>(d, false);
    auto g = fit<5>(v, true);
    for (int i = 0; i <= 100; i++) {
        double x = i * .01;
        double slope = 1 + x * (3 * k[0] + x * (5 * k[1] + x * 7 * k[2]));
        double gain = 1 + x * (g[0] + x * (g[1] + x * (g[2] + x * (g[3] + x * g[4]))));
        if (!(slope > .15 && slope < 3 && gain > .65 && gain < 8))
            return false;
    }
    p.kr2 = k[0];
    p.kr1 = k[1];
    p.kr0 = k[2];
    p.k0 = g[0];
    p.k1 = g[1];
    p.k2 = g[2];
    p.k3 = g[3];
    p.k4 = g[4];
    p.enableLens = p.enableVignette = 1;
    disableIdentityTransforms(p);
    return p.enableLens && p.enableVignette;
}
} // namespace sony
