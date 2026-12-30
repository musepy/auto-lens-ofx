/*
 * Implements the host-independent correction pipeline used by CPU rendering
 * and tests: transfer decode, source-space vignette, fused geometry,
 * per-channel TCA, reconstruction, and transfer encode. MetalKernel.mm mirrors
 * this behavior; changes require parity checks. Coordinates map corrected
 * destination pixels back to uncorrected source pixels.
 */
#ifndef LENS_CORRECTOR_OFX_CORRECTION_MATH_H
#define LENS_CORRECTOR_OFX_CORRECTION_MATH_H

#include <algorithm>
#include <cmath>
#include "RenderParams.h"

namespace correctionmath {

enum WorkingTransfer {
    Linear = 0,
    DaVinciIntermediate = 1,
    SRGB = 2,
    Rec709 = 3,
    Gamma22 = 4,
    Gamma24 = 5,
    Gamma26 = 6,
    ARRILogC3EI800 = 7,
    ARRILogC4 = 8,
    BlackmagicFilmGen5 = 9,
    REDLog3G10 = 10,
    SonySLog3 = 11,
    CanonLog2 = 12,
    CanonLog3 = 13,
    PanasonicVLog = 14,
    ACEScc = 15,
    ACEScct = 16,
    AppleLog = 17,
    Cineon = 18,
    Rec2100HLG = 19,
    ST2084PQ = 20,
    WorkingTransferCount = 21,
};

struct ChannelCoordinates {
    float redX, redY;
    float greenX, greenY;
    float blueX, blueY;
};

inline float distortionRatio(float r2, float k0, float k1, float k2, float k3) {
    return ((k0 * r2 + k1) * r2 + k2) * r2 + k3;
}

inline float tcaRatio(float r, int model, float linear,
                      float b, float c, float v) {
    return model == 1 ? (b * r * r + c * r + v) : linear;
}

inline float inverseTCARatio(float rd, float b, float c, float v) {
    if (rd <= 1.0e-12f) return 1.0f;
    float ru = rd;
    for (int i = 0; i < 8; ++i) {
        const float ru2 = ru * ru;
        const float f = b * ru2 * ru + c * ru2 + v * ru - rd;
        const float derivative = 3.0f * b * ru2 + 2.0f * c * ru + v;
        if (std::abs(derivative) < 1.0e-8f) break;
        ru -= f / derivative;
    }
    return ru > 0.0f ? ru / rd : 1.0f;
}

inline float normalizedProjectionFocal(float focalMM, float cropFactor) {
    constexpr float fullFrameDiagonalMM = 43.2666153f;
    return 2.0f * std::max(focalMM, 0.1f) * std::max(cropFactor, 0.01f) /
           fullFrameDiagonalMM;
}

struct Vec2 { float x, y; };
struct Vec3 { float x, y, z; };

inline float sinc(float x) {
    if (std::abs(x) < 1.0e-7f) return 1.0f;
    constexpr float pi = 3.14159265358979323846f;
    const float p = pi * x;
    return std::sin(p) / p;
}

inline float reconstructionWeight(float distance, int mode) {
    const float x = std::abs(distance);
    if (mode == 0) return std::max(1.0f - x, 0.0f);
    if (mode == 2) return x < 3.0f ? sinc(x) * sinc(x / 3.0f) : 0.0f;
    constexpr float b = 1.0f / 3.0f, c = 1.0f / 3.0f;
    if (x < 1.0f)
        return ((12.0f - 9.0f * b - 6.0f * c) * x * x * x +
                (-18.0f + 12.0f * b + 6.0f * c) * x * x +
                (6.0f - 2.0f * b)) / 6.0f;
    if (x < 2.0f)
        return ((-b - 6.0f * c) * x * x * x +
                (6.0f * b + 30.0f * c) * x * x +
                (-12.0f * b - 48.0f * c) * x +
                (8.0f * b + 24.0f * c)) / 6.0f;
    return 0.0f;
}

inline Vec3 normalize3(Vec3 v) {
    const float n = std::sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
    if (!(n > 1.0e-12f) || !std::isfinite(n)) return {0.0f, 0.0f, 1.0f};
    return {v.x / n, v.y / n, v.z / n};
}

inline Vec3 unproject(Vec2 p, int projection, float focal) {
    const float f = std::max(std::abs(focal), 1.0e-6f);
    if (projection == 2) {
        const float lon = p.x / f;
        return normalize3({std::sin(lon), p.y / f, std::cos(lon)});
    }
    if (projection == 3) {
        const float lon = p.x / f, lat = p.y / f;
        const float cl = std::cos(lat);
        return {cl * std::sin(lon), std::sin(lat), cl * std::cos(lon)};
    }
    if (projection == 0) return normalize3({p.x / f, p.y / f, 1.0f});

    const float radius = std::hypot(p.x, p.y);
    if (radius <= 1.0e-12f) return {0.0f, 0.0f, 1.0f};
    float theta = 0.0f;
    const float q = radius / f;
    switch (projection) {
        case 4: theta = std::asin(std::min(q, 1.0f)); break;
        case 5: theta = 2.0f * std::atan(q * 0.5f); break;
        case 6: theta = 2.0f * std::asin(std::min(q * 0.5f, 1.0f)); break;
        case 7: theta = std::asin(std::clamp(q / 1.47f, -1.0f, 1.0f)) / 0.713f; break;
        default: theta = q; break;
    }
    const float s = std::sin(theta), inv = 1.0f / radius;
    return {s * p.x * inv, s * p.y * inv, std::cos(theta)};
}

inline Vec2 project(Vec3 ray, int projection, float focal) {
    ray = normalize3(ray);
    const float f = std::max(std::abs(focal), 1.0e-6f);
    if (projection == 2) {
        const float h = std::max(std::hypot(ray.x, ray.z), 1.0e-8f);
        return {f * std::atan2(ray.x, ray.z), f * ray.y / h};
    }
    if (projection == 3) {
        return {f * std::atan2(ray.x, ray.z),
                f * std::asin(std::clamp(ray.y, -1.0f, 1.0f))};
    }
    if (projection == 0) {
        if (ray.z <= 1.0e-8f) return {1.6e16f, 1.6e16f};
        return {f * ray.x / ray.z, f * ray.y / ray.z};
    }

    const float planar = std::hypot(ray.x, ray.y);
    if (planar <= 1.0e-12f) return {0.0f, 0.0f};
    const float theta = std::atan2(planar, ray.z);
    float radius = f * theta;
    switch (projection) {
        case 4: radius = f * std::sin(theta); break;
        case 5: radius = 2.0f * f * std::tan(theta * 0.5f); break;
        case 6: radius = 2.0f * f * std::sin(theta * 0.5f); break;
        case 7: radius = 1.47f * f * std::sin(0.713f * theta); break;
        default: break;
    }
    return {radius * ray.x / planar, radius * ray.y / planar};
}

inline Vec3 rotateRay(Vec3 v, float yaw, float pitch, float roll) {
    const float cy = std::cos(yaw), sy = std::sin(yaw);
    const float cp = std::cos(pitch), sp = std::sin(pitch);
    const float cr = std::cos(roll), sr = std::sin(roll);
    Vec3 a {cy * v.x + sy * v.z, v.y, -sy * v.x + cy * v.z};
    Vec3 b {a.x, cp * a.y - sp * a.z, sp * a.y + cp * a.z};
    return {cr * b.x - sr * b.y, sr * b.x + cr * b.y, b.z};
}

inline float rawDistortionRatio(float r, const RenderParams& p) {
    const float r2 = r * r;
    switch (p.distortionModel) {
        case 1: return 1.0f - p.kr0 + p.kr0 * r2;
        case 2: return 1.0f + p.kr0 * r2 + p.kr1 * r2 * r2;
        case 3: {
            const float d = 1.0f - p.kr0 - p.kr1 - p.kr2;
            return ((p.kr0 * r + p.kr1) * r + p.kr2) * r + d;
        }
        case 4: {
            if (r <= 1.0e-12f) return 1.0f;
            const float t = std::atan(r), t2 = t * t;
            return t * (((p.kr0 * t2 + p.kr1) * t2 + p.kr2) * t2 + p.kr3) / r;
        }
        default: return distortionRatio(r2, p.kr0, p.kr1, p.kr2, p.kr3);
    }
}

inline Vec2 distortForward(Vec2 n, const RenderParams& p, float strength) {
    const float ratio = 1.0f + strength * (rawDistortionRatio(std::hypot(n.x, n.y), p) - 1.0f);
    const float x = n.x, y = n.y, r2 = x * x + y * y;
    return {
        x * ratio + strength * (2.0f * p.tangentialP1 * x * y + p.tangentialP2 * (r2 + 2.0f * x * x)),
        y * ratio + strength * (p.tangentialP1 * (r2 + 2.0f * y * y) + 2.0f * p.tangentialP2 * x * y)
    };
}

inline Vec2 distortDNGPlane(Vec2 n, float k0, float k1, float k2, float k3,
                            float p1, float p2, float strength) {
    const float x = n.x, y = n.y, r2 = x * x + y * y;
    const float ratio = 1.0f + strength * ((((k0 * r2 + k1) * r2 + k2) * r2 + k3) - 1.0f);
    return {
        x * ratio + strength * (2.0f * p1 * x * y + p2 * (r2 + 2.0f * x * x)),
        y * ratio + strength * (p1 * (r2 + 2.0f * y * y) + 2.0f * p2 * x * y)
    };
}

inline Vec2 applyDNGPlane(Vec2 n, float k0, float k1, float k2, float k3,
                          float p1, float p2, const RenderParams& p) {
    if (p.distortionDirection == 0)
        return distortDNGPlane(n, k0, k1, k2, k3, p1, p2, p.strength);
    Vec2 guess = n;
    for (int i = 0; i < 10; ++i) {
        const Vec2 f = distortDNGPlane(guess, k0, k1, k2, k3, p1, p2, p.strength);
        guess.x += 0.75f * (n.x - f.x); guess.y += 0.75f * (n.y - f.y);
    }
    return guess;
}

inline Vec2 applyDistortion(Vec2 n, const RenderParams& p) {
    if (p.distortionDirection == 0) return distortForward(n, p, p.strength);
    Vec2 guess = n;
    for (int i = 0; i < 10; ++i) {
        const Vec2 f = distortForward(guess, p, p.strength);
        guess.x += 0.75f * (n.x - f.x);
        guess.y += 0.75f * (n.y - f.y);
    }
    return guess;
}

inline ChannelCoordinates composeCoordinates(float x, float y,
                                             float cx, float cy, float maxRadius,
                                             const RenderParams& p) {
    const float dx = x - cx;
    const float dy = y - cy;
    const float norm = p.coordinateScale > 0.0f ? p.coordinateScale
                                                : 1.0f / std::max(maxRadius, 1.0e-6f);
    const float scaleFactor = p.distortionDirection == 0
        ? 1.0f / std::max(p.imageScale, 1.0e-6f) : p.imageScale;
    Vec2 mapped {dx * scaleFactor * norm, dy * scaleFactor * norm};
    if (p.enableGeometry) {
        if (p.projectionFocal > 0.0f) {
            const int fromProjection = p.distortionDirection == 0 ? p.targetProjection : p.sourceProjection;
            const int toProjection = p.distortionDirection == 0 ? p.sourceProjection : p.targetProjection;
            const float direction = p.distortionDirection == 0 ? 1.0f : -1.0f;
            Vec3 ray = unproject(mapped, fromProjection, p.projectionFocal);
            ray = rotateRay(ray, direction * p.perspectiveYaw * p.strength,
                            direction * p.perspectivePitch * p.strength,
                            direction * p.perspectiveRoll * p.strength);
            const Vec2 projected = project(ray, toProjection, p.projectionFocal);
            mapped.x += p.strength * (projected.x - mapped.x);
            mapped.y += p.strength * (projected.y - mapped.y);
        }
    }
    const Vec2 beforeDistortion = mapped;
    if (p.enableLens) mapped = applyDistortion(mapped, p);
    const float gx = cx + mapped.x / norm;
    const float gy = cy + mapped.y / norm;
    ChannelCoordinates c {
        gx, gy, gx, gy, gx, gy,
    };
    if (p.enableTCA) {
        if (p.tcaModel == 2) {
            Vec2 red = applyDNGPlane(beforeDistortion, p.planeR0, p.planeR1,
                                       p.planeR2, p.planeR3, p.planeRP1, p.planeRP2,
                                       p);
            Vec2 blue = applyDNGPlane(beforeDistortion, p.planeB0, p.planeB1,
                                        p.planeB2, p.planeB3, p.planeBP1, p.planeBP2,
                                        p);
            const float edgeRadiusPx = 1.0f / norm;
            const float rf = 1.0f + p.strength * p.tcaRedEdgeShift /
                                      std::max(edgeRadiusPx, 1.0f);
            const float bf = 1.0f + p.strength * p.tcaBlueEdgeShift /
                                      std::max(edgeRadiusPx, 1.0f);
            c.redX = cx + red.x * rf / norm; c.redY = cy + red.y * rf / norm;
            c.blueX = cx + blue.x * bf / norm; c.blueY = cy + blue.y * bf / norm;
        } else {
            const float sourceRadius = std::hypot(mapped.x, mapped.y);
            const float edgeRadiusPx = 1.0f / norm;
            const float redFine = p.tcaRedEdgeShift / std::max(edgeRadiusPx, 1.0f);
            const float blueFine = p.tcaBlueEdgeShift / std::max(edgeRadiusPx, 1.0f);
            float red, blue;
            if (p.distortionDirection != 0) {
                red = p.tcaModel == 1 ? inverseTCARatio(sourceRadius, p.tcaBr, p.tcaCr, p.tcaVr + redFine)
                                      : 1.0f / std::max(p.tcaKr + redFine, 1.0e-8f);
                blue = p.tcaModel == 1 ? inverseTCARatio(sourceRadius, p.tcaBb, p.tcaCb, p.tcaVb + blueFine)
                                       : 1.0f / std::max(p.tcaKb + blueFine, 1.0e-8f);
            } else {
                red = tcaRatio(sourceRadius, p.tcaModel, p.tcaKr, p.tcaBr, p.tcaCr, p.tcaVr) + redFine;
                blue = tcaRatio(sourceRadius, p.tcaModel, p.tcaKb, p.tcaBb, p.tcaCb, p.tcaVb) + blueFine;
            }
            red = 1.0f + p.strength * (red - 1.0f);
            blue = 1.0f + p.strength * (blue - 1.0f);
            c.redX = cx + mapped.x * red / norm;
            c.redY = cy + mapped.y * red / norm;
            c.blueX = cx + mapped.x * blue / norm;
            c.blueY = cy + mapped.y * blue / norm;
        }
    }
    if (p.enableCreativeTCA) {
        const float r = std::hypot(mapped.x, mapped.y);
        const float redDelta = p.creativeTCAModel == 1
            ? p.creativeTCABr * r * r + p.creativeTCACr * r + p.creativeTCAVr
            : p.creativeTCAKr;
        const float blueDelta = p.creativeTCAModel == 1
            ? p.creativeTCABb * r * r + p.creativeTCACb * r + p.creativeTCAVb
            : p.creativeTCAKb;
        const float redFactor = 1.0f + p.strength * redDelta;
        const float blueFactor = 1.0f + p.strength * blueDelta;
        c.redX = cx + (c.redX - cx) * redFactor;
        c.redY = cy + (c.redY - cy) * redFactor;
        c.blueX = cx + (c.blueX - cx) * blueFactor;
        c.blueY = cy + (c.blueY - cy) * blueFactor;
    }
    return c;
}

inline float estimateAutoScale(const RenderParams& input, int width, int height) {
    if (width < 2 || height < 2) return 1.0f;
    RenderParams p = input;
    p.autoScale = 0;
    const float cx = p.centerX * (width - 1), cy = p.centerY * (height - 1);
    float maxR = 0.0f;
    for (float px : {0.0f, float(width - 1)})
        for (float py : {0.0f, float(height - 1)})
            maxR = std::max(maxR, std::hypot(px - cx, py - cy));
    // How far outside the frame the worst border point falls when zoomed in by this much.
    auto requiredAt = [&](float zoom) {
        p.imageScale = p.distortionDirection == 0 ? input.imageScale * zoom : input.imageScale / zoom;
        float required = 1.0f;
        for (int i = 0; i <= 64; ++i) {
            const float t = i / 64.0f;
            const Vec2 points[4] = {{t * (width - 1), 0.0f},
                                    {t * (width - 1), float(height - 1)},
                                    {0.0f, t * (height - 1)},
                                    {float(width - 1), t * (height - 1)}};
            for (const Vec2& point : points) {
                const auto c = composeCoordinates(point.x, point.y, cx, cy, maxR, p);
                const float xs[3] = {c.redX, c.greenX, c.blueX};
                const float ys[3] = {c.redY, c.greenY, c.blueY};
                for (int ch = 0; ch < 3; ++ch) {
                    const float xr = xs[ch] >= cx ? (xs[ch] - cx) / std::max(width - 1.0f - cx, 1.0f)
                                                  : (cx - xs[ch]) / std::max(cx, 1.0f);
                    const float yr = ys[ch] >= cy ? (ys[ch] - cy) / std::max(height - 1.0f - cy, 1.0f)
                                                  : (cy - ys[ch]) / std::max(cy, 1.0f);
                    if (std::isfinite(xr) && std::isfinite(yr)) required = std::max(required, std::max(xr, yr));
                }
            }
        }
        return required;
    };
    // Less than half a pixel of an 8K frame: not a gap worth cropping for.
    constexpr float tolerance = 1.0001f;
    float low = 1.0f, high = 1.0f;
    if (requiredAt(1.0f) > tolerance) {
        do {
            low = high;
            high *= 1.05f;
        } while (high < 8.0f && requiredAt(high) > tolerance);
        for (int i = 0; i < 16; ++i) {
            const float middle = 0.5f * (low + high);
            (requiredAt(middle) > tolerance ? low : high) = middle;
        }
    }
    return p.distortionDirection == 0 ? high : 1.0f / high;
}

inline float vignetteGain(float r2, float k0, float k1, float k2,
                          float k3, float k4) {
    return 1.0f + r2 * (k0 + r2 * (k1 + r2 * (k2 + r2 * (k3 + r2 * k4))));
}

inline Vec2 displayToRawNormalized(float u, float v, int orientation) {
    switch (orientation) {
        case 2: return {1.0f - u, v};
        case 3: return {1.0f - u, 1.0f - v};
        case 4: return {u, 1.0f - v};
        case 5: return {v, u};
        case 6: return {v, 1.0f - u};
        case 7: return {1.0f - v, 1.0f - u};
        case 8: return {1.0f - v, u};
        default: return {u, v};
    }
}

inline float dngGainMapGain(float x, float y, int width, int height, int channel,
                            const RenderParams& p, const float* gainMap) {
    if (!gainMap || p.gainMapPointsV <= 0 || p.gainMapPointsH <= 0 ||
        p.gainMapSpacingV <= 0.0f || p.gainMapSpacingH <= 0.0f ||
        p.gainMapActiveWidth <= 0.0f || p.gainMapActiveHeight <= 0.0f)
        return 1.0f;
    const float u = x / std::max(width - 1.0f, 1.0f);
    const float v = y / std::max(height - 1.0f, 1.0f);
    const Vec2 raw = displayToRawNormalized(u, v, p.gainMapOrientation);
    const float rawX = p.gainMapCropX + raw.x * std::max(p.gainMapCropWidth - 1.0f, 0.0f);
    const float rawY = p.gainMapCropY + raw.y * std::max(p.gainMapCropHeight - 1.0f, 0.0f);
    const float colF = ((rawX + 0.5f) / p.gainMapActiveWidth - p.gainMapOriginH) /
                       p.gainMapSpacingH;
    const float rowF = ((rawY + 0.5f) / p.gainMapActiveHeight - p.gainMapOriginV) /
                       p.gainMapSpacingV;
    const float col = std::clamp(colF, 0.0f, float(p.gainMapPointsH - 1));
    const float row = std::clamp(rowF, 0.0f, float(p.gainMapPointsV - 1));
    const int x0 = int(std::floor(col)), y0 = int(std::floor(row));
    const int x1 = std::min(x0 + 1, p.gainMapPointsH - 1);
    const int y1 = std::min(y0 + 1, p.gainMapPointsV - 1);
    const float tx = col - x0, ty = row - y0;
    const int ch = std::clamp(channel, 0, 2);
    auto sample = [&](int gx, int gy) {
        return gainMap[(gy * p.gainMapPointsH + gx) * 3 + ch];
    };
    return (1.0f - ty) * ((1.0f - tx) * sample(x0, y0) + tx * sample(x1, y0)) +
           ty * ((1.0f - tx) * sample(x0, y1) + tx * sample(x1, y1));
}

inline float profileVignetteGain(float sourceDx, float sourceDy,
                                 float maxRadius, const RenderParams& p) {
    if (p.vignetteModel == 1) {
        const float s = p.vignetteNormScale;
        const float r2 = (sourceDx * sourceDx + sourceDy * sourceDy) * s * s;
        const float attenuation = 1.0f + r2 * (p.k0 + r2 * (p.k1 + r2 * p.k2));
        return 1.0f / std::max(attenuation, 1.0e-6f);
    }
    const float r2 = (sourceDx * sourceDx + sourceDy * sourceDy) /
                     std::max(maxRadius * maxRadius, 1.0e-6f);
    return vignetteGain(r2, p.k0, p.k1, p.k2, p.k3, p.k4);
}

inline float strengthGain(float gain, float strength) {
    return std::exp2(strength * std::log2(std::max(gain, 1.0e-6f)));
}

inline float signedPow(float x, float p) {
    return std::copysign(std::pow(std::abs(x), p), x);
}

inline float decodePower(float encoded, float gamma) {
    return signedPow(encoded, gamma);
}

inline float encodePower(float linear, float gamma) {
    return signedPow(linear, 1.0f / gamma);
}

inline float decode(float v, int transfer) {
    switch (transfer) {
        case DaVinciIntermediate:
            return v <= 0.02740668f
                ? v / 10.44426855f
                : std::exp2(v / 0.07329248f - 7.0f) - 0.0075f;
        case SRGB: {
            const float a = std::abs(v);
            const float l = a <= 0.04045f ? a / 12.92f
                                           : std::pow((a + 0.055f) / 1.055f, 2.4f);
            return std::copysign(l, v);
        }
        case Rec709: {
            const float a = std::abs(v);
            const float l = a < 0.081f ? a / 4.5f
                                        : std::pow((a + 0.099f) / 1.099f, 1.0f / 0.45f);
            return std::copysign(l, v);
        }
        case Gamma22: return decodePower(v, 2.2f);
        case Gamma24: return decodePower(v, 2.4f);
        case Gamma26: return decodePower(v, 2.6f);
        case ARRILogC3EI800: {
            constexpr float cut = 0.010591f, a = 5.555556f, b = 0.052272f;
            constexpr float c = 0.247190f, d = 0.385537f;
            constexpr float e = 5.367655f, f = 0.092809f;
            return v > e * cut + f ? (std::pow(10.0f, (v - d) / c) - b) / a
                                    : (v - f) / e;
        }
        case ARRILogC4: {
            constexpr float a = 2231.82630907f, b = 0.907135874878f;
            constexpr float c = 0.0928641251222f, s = 0.113597208611f;
            constexpr float t = -0.0180569961199f;
            return v >= 0.0f ? (std::exp2(14.0f * ((v - c) / b) + 6.0f) - 64.0f) / a
                             : v * s + t;
        }
        case BlackmagicFilmGen5: {
            constexpr float a = 0.0869287606549f, b = 0.00549407243226f;
            constexpr float c = 0.530013339229f, d = 8.28360593240f;
            constexpr float e = 0.0924657534247f, logCut = d * 0.005f + e;
            return v < logCut ? (v - e) / d : std::exp((v - c) / a) - b;
        }
        case REDLog3G10: {
            constexpr float a = 0.224282f, b = 155.975327f, c = 0.01f, g = 15.1927f;
            return v < 0.0f ? v / g - c
                            : (std::pow(10.0f, std::abs(v) / a) - 1.0f) / b - c;
        }
        case SonySLog3:
            return v >= 171.2102946929f / 1023.0f
                ? std::pow(10.0f, (v * 1023.0f - 420.0f) / 261.5f) * 0.19f - 0.01f
                : (v * 1023.0f - 95.0f) * 0.01125f / (171.2102946929f - 95.0f);
        case CanonLog2: {
            constexpr float offset = 0.092864125f, slope = 0.24136077f, scale = 87.09937546f;
            const float x = v < offset
                ? -(std::pow(10.0f, (offset - v) / slope) - 1.0f) / scale
                :  (std::pow(10.0f, (v - offset) / slope) - 1.0f) / scale;
            return x * 0.9f;
        }
        case CanonLog3: {
            float x;
            if (v < 0.097465473f)
                x = -(std::pow(10.0f, (0.12783901f - v) / 0.36726845f) - 1.0f) / 14.98325f;
            else if (v <= 0.15277891f)
                x = (v - 0.12512219f) / 1.9754798f;
            else
                x = (std::pow(10.0f, (v - 0.12240537f) / 0.36726845f) - 1.0f) / 14.98325f;
            return x * 0.9f;
        }
        case PanasonicVLog:
            return v < 0.181f ? (v - 0.125f) / 5.6f
                              : std::pow(10.0f, (v - 0.598206f) / 0.241514f) - 0.00873f;
        case ACEScc: {
            constexpr float threshold = (9.72f - 15.0f) / 17.52f;
            return v < threshold
                ? (std::exp2(v * 17.52f - 9.72f) - std::exp2(-16.0f)) * 2.0f
                : std::min(std::exp2(v * 17.52f - 9.72f), 65504.0f);
        }
        case ACEScct:
            return v > 0.155251141552511f ? std::exp2(v * 17.52f - 9.72f)
                                         : (v - 0.0729055341958355f) / 10.5402377416545f;
        case AppleLog: {
            constexpr float r0 = -0.05641088f, sigma = 47.28711236f;
            constexpr float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
            constexpr float pt = sigma * (0.01f - r0) * (0.01f - r0);
            if (v >= pt) return std::exp2((v - delta) / gamma) - beta;
            if (v >= 0.0f) return std::sqrt(v / sigma) + r0;
            return r0;
        }
        case Cineon: {
            const float black = std::pow(10.0f, (95.0f - 685.0f) / 300.0f);
            return (std::pow(10.0f, (1023.0f * v - 685.0f) / 300.0f) - black) /
                   (1.0f - black);
        }
        case Rec2100HLG: {
            constexpr float a = 0.17883277f, b = 0.28466892f, c = 0.55991073f;
            return v <= 0.5f ? std::copysign(4.0f * v * v, v) / 12.0f
                             : (std::exp((v - c) / a) + b) / 12.0f;
        }
        case ST2084PQ: {
            constexpr float m1 = 2610.0f / 16384.0f, m2 = 2523.0f / 4096.0f * 128.0f;
            constexpr float c1 = 3424.0f / 4096.0f, c2 = 2413.0f / 4096.0f * 32.0f;
            constexpr float c3 = 2392.0f / 4096.0f * 32.0f;
            const float sign = std::copysign(1.0f, v);
            const float vp = std::pow(std::abs(v), 1.0f / m2);
            const float numerator = std::max(vp - c1, 0.0f);
            return sign * std::pow(numerator / std::max(c2 - c3 * vp, 1.0e-10f), 1.0f / m1);
        }
        default:
            return v;
    }
}

inline float encode(float linear, int transfer) {
    switch (transfer) {
        case DaVinciIntermediate:
            return linear <= 0.00262409f
                ? linear * 10.44426855f
                : (std::log2(linear + 0.0075f) + 7.0f) * 0.07329248f;
        case SRGB: {
            const float a = std::abs(linear);
            const float v = a <= 0.0031308f ? 12.92f * a
                                             : 1.055f * std::pow(a, 1.0f / 2.4f) - 0.055f;
            return std::copysign(v, linear);
        }
        case Rec709: {
            const float a = std::abs(linear);
            const float v = a < 0.018f ? 4.5f * a
                                        : 1.099f * std::pow(a, 0.45f) - 0.099f;
            return std::copysign(v, linear);
        }
        case Gamma22: return encodePower(linear, 2.2f);
        case Gamma24: return encodePower(linear, 2.4f);
        case Gamma26: return encodePower(linear, 2.6f);
        case ARRILogC3EI800: {
            constexpr float cut = 0.010591f, a = 5.555556f, b = 0.052272f;
            constexpr float c = 0.247190f, d = 0.385537f;
            constexpr float e = 5.367655f, f = 0.092809f;
            return linear > cut ? c * std::log10(a * linear + b) + d : e * linear + f;
        }
        case ARRILogC4: {
            constexpr float a = 2231.82630907f, b = 0.907135874878f;
            constexpr float c = 0.0928641251222f, s = 0.113597208611f;
            constexpr float t = -0.0180569961199f;
            return linear >= t ? (std::log2(a * linear + 64.0f) - 6.0f) / 14.0f * b + c
                               : (linear - t) / s;
        }
        case BlackmagicFilmGen5: {
            constexpr float a = 0.0869287606549f, b = 0.00549407243226f;
            constexpr float c = 0.530013339229f, d = 8.28360593240f;
            constexpr float e = 0.0924657534247f;
            return linear < 0.005f ? d * linear + e : a * std::log(linear + b) + c;
        }
        case REDLog3G10: {
            constexpr float a = 0.224282f, b = 155.975327f, c = 0.01f, g = 15.1927f;
            const float x = linear + c;
            return x < 0.0f ? x * g : a * std::log10(x * b + 1.0f);
        }
        case SonySLog3:
            return linear >= 0.01125f
                ? (420.0f + std::log10((linear + 0.01f) / 0.19f) * 261.5f) / 1023.0f
                : (linear * (171.2102946929f - 95.0f) / 0.01125f + 95.0f) / 1023.0f;
        case CanonLog2: {
            constexpr float offset = 0.092864125f, slope = 0.24136077f, scale = 87.09937546f;
            const float x = linear / 0.9f;
            return x < 0.0f ? -(slope * std::log10(-x * scale + 1.0f) - offset)
                            :   slope * std::log10( x * scale + 1.0f) + offset;
        }
        case CanonLog3: {
            const float x = linear / 0.9f;
            if (x < -0.014f) return -0.36726845f * std::log10(-x * 14.98325f + 1.0f) + 0.12783901f;
            if (x <= 0.014f) return 1.9754798f * x + 0.12512219f;
            return 0.36726845f * std::log10(x * 14.98325f + 1.0f) + 0.12240537f;
        }
        case PanasonicVLog:
            return linear < 0.01f ? 5.6f * linear + 0.125f
                                  : 0.241514f * std::log10(linear + 0.00873f) + 0.598206f;
        case ACEScc:
            if (linear < 0.0f) return (-16.0f + 9.72f) / 17.52f;
            if (linear < std::exp2(-15.0f))
                return (std::log2(std::exp2(-16.0f) + linear * 0.5f) + 9.72f) / 17.52f;
            return (std::log2(linear) + 9.72f) / 17.52f;
        case ACEScct:
            return linear <= 0.0078125f ? 10.5402377416545f * linear + 0.0729055341958355f
                                       : (std::log2(linear) + 9.72f) / 17.52f;
        case AppleLog: {
            constexpr float r0 = -0.05641088f, sigma = 47.28711236f;
            constexpr float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
            if (linear >= 0.01f) return gamma * std::log2(linear + beta) + delta;
            if (linear >= r0) return sigma * (linear - r0) * (linear - r0);
            return 0.0f;
        }
        case Cineon: {
            const float black = std::pow(10.0f, (95.0f - 685.0f) / 300.0f);
            const float argument = std::max(linear * (1.0f - black) + black, 1.0e-10f);
            return (685.0f + 300.0f * std::log10(argument)) / 1023.0f;
        }
        case Rec2100HLG: {
            constexpr float a = 0.17883277f, b = 0.28466892f, c = 0.55991073f;
            const float e = 12.0f * linear;
            return e <= 1.0f ? 0.5f * std::copysign(std::sqrt(std::abs(e)), e)
                             : a * std::log(e - b) + c;
        }
        case ST2084PQ: {
            constexpr float m1 = 2610.0f / 16384.0f, m2 = 2523.0f / 4096.0f * 128.0f;
            constexpr float c1 = 3424.0f / 4096.0f, c2 = 2413.0f / 4096.0f * 32.0f;
            constexpr float c3 = 2392.0f / 4096.0f * 32.0f;
            const float sign = std::copysign(1.0f, linear);
            const float yp = std::pow(std::abs(linear), m1);
            return sign * std::pow((c1 + c2 * yp) / (1.0f + c3 * yp), m2);
        }
        default:
            return linear;
    }
}

inline float applyLinearGain(float encoded, float gain, int transfer) {
    return encode(decode(encoded, transfer) * gain, transfer);
}

}

#endif
