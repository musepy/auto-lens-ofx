/*
 * Implements the Objective-C++ Metal bridge and embedded MSL correction kernel.
 * It compiles one pipeline per device, binds OFX buffers/parameters/GainMap,
 * dispatches a fused correction pass, and commits without waiting. The MSL
 * RenderParams layout and correction behavior must mirror the C++ definitions.
 */

#import <Metal/Metal.h>
#include "MetalKernel.h"

static const char* kLensCorrectionKernelSource = R"(
#include <metal_stdlib>
using namespace metal;

struct RenderParams {
    int   width;
    int   height;
    int   srcStrideFloats;
    int   dstStrideFloats;
    float centerX, centerY;
    float kr0, kr1, kr2, kr3;
    float k0, k1, k2, k3, k4;
    float strength;
    int   inputTransfer;
    int   edgeMode;
    int   reconstruction;
    int   enableLens;
    int   enableVignette;
    int   enableTCA;
    int   enableGeometry;
    int   tcaModel;
    float tcaKr, tcaKb;
    float tcaBr, tcaCr, tcaVr;
    float tcaBb, tcaCb, tcaVb;
    int enableCreativeTCA;
    int creativeTCAModel;
    float creativeTCAKr, creativeTCAKb;
    float creativeTCABr, creativeTCACr, creativeTCAVr;
    float creativeTCABb, creativeTCACb, creativeTCAVb;
    int distortionModel;
    int distortionDirection;
    int sourceProjection;
    int targetProjection;
    float coordinateScale;
    float projectionFocal;
    float imageScale;
    int autoScale;
    float tangentialP1, tangentialP2;
    float perspectiveYaw, perspectivePitch, perspectiveRoll;
    float tcaRedEdgeShift, tcaBlueEdgeShift;
    int vignetteModel;
    float vignetteNormScale;
    int gainMapPointsV, gainMapPointsH;
    int gainMapOrientation;
    float gainMapSpacingV, gainMapSpacingH;
    float gainMapOriginV, gainMapOriginH;
    float gainMapActiveWidth, gainMapActiveHeight;
    float gainMapCropX, gainMapCropY;
    float gainMapCropWidth, gainMapCropHeight;
    float planeR0, planeR1, planeR2, planeR3;
    float planeB0, planeB1, planeB2, planeB3;
    float planeRP1, planeRP2, planeBP1, planeBP2;
};

static inline float4 bilinearSample(device const float* src, float sx, float sy,
                                     int width, int height, int stride, int edgeMode)
{
    if (edgeMode == 0 && (sx < 0.0f || sx > float(width - 1) || sy < 0.0f || sy > float(height - 1))) {
        return float4(0.0f, 0.0f, 0.0f, 0.0f);
    }

    int x0, y0, x1, y1;
    if (edgeMode == 2) {
        auto mirrorCoord = [](int coord, int maxVal) -> int {
            if (maxVal <= 1) return 0;
            int period = 2 * (maxVal - 1);
            coord = ((coord % period) + period) % period;
            return coord < maxVal ? coord : period - coord;
        };
        int fx0 = int(floor(sx));
        int fy0 = int(floor(sy));
        x0 = mirrorCoord(fx0, width);
        x1 = mirrorCoord(fx0 + 1, width);
        y0 = mirrorCoord(fy0, height);
        y1 = mirrorCoord(fy0 + 1, height);
    } else {
        x0 = clamp(int(floor(sx)), 0, width  - 1);
        y0 = clamp(int(floor(sy)), 0, height - 1);
        x1 = clamp(x0 + 1,         0, width  - 1);
        y1 = clamp(y0 + 1,         0, height - 1);
    }

    float tx = sx - floor(sx);
    float ty = sy - floor(sy);

    int idx00 = y0 * stride + x0 * 4;
    int idx10 = y0 * stride + x1 * 4;
    int idx01 = y1 * stride + x0 * 4;
    int idx11 = y1 * stride + x1 * 4;

    float4 p00 = float4(src[idx00], src[idx00+1], src[idx00+2], src[idx00+3]);
    float4 p10 = float4(src[idx10], src[idx10+1], src[idx10+2], src[idx10+3]);
    float4 p01 = float4(src[idx01], src[idx01+1], src[idx01+2], src[idx01+3]);
    float4 p11 = float4(src[idx11], src[idx11+1], src[idx11+2], src[idx11+3]);

    return mix(mix(p00, p10, tx), mix(p01, p11, tx), ty);
}

static inline float reconstructionSinc(float x) {
    if (abs(x) < 1.0e-7f) return 1.0f;
    float p = M_PI_F * x;
    return sin(p) / p;
}

static inline float reconstructionWeight(float distance, int mode) {
    float x = abs(distance);
    if (mode == 0) return max(1.0f - x, 0.0f);
    if (mode == 2) return x < 3.0f ? reconstructionSinc(x) * reconstructionSinc(x / 3.0f) : 0.0f;
    constexpr float b = 1.0f / 3.0f, c = 1.0f / 3.0f;
    if (x < 1.0f)
        return ((12.0f - 9.0f * b - 6.0f * c) * x * x * x +
                (-18.0f + 12.0f * b + 6.0f * c) * x * x + 6.0f - 2.0f * b) / 6.0f;
    if (x < 2.0f)
        return ((-b - 6.0f * c) * x * x * x + (6.0f * b + 30.0f * c) * x * x +
                (-12.0f * b - 48.0f * c) * x + 8.0f * b + 24.0f * c) / 6.0f;
    return 0.0f;
}

static inline int reconstructionIndex(int value, int size, int edgeMode) {
    if (edgeMode == 2) {
        if (size <= 1) return 0;
        int period = 2 * (size - 1);
        value = ((value % period) + period) % period;
        return value < size ? value : period - value;
    }
    return clamp(value, 0, size - 1);
}

static inline float reconstructedChannel(device const float* src, float sx, float sy,
                                          int width, int height, int stride,
                                          int channel, constant RenderParams& p) {
    if (p.reconstruction == 0)
        return bilinearSample(src, sx, sy, width, height, stride, p.edgeMode)[channel];
    if (p.edgeMode == 0 && (sx < 0.0f || sx > float(width - 1) ||
                            sy < 0.0f || sy > float(height - 1))) return 0.0f;
    int mode = clamp(p.reconstruction, 0, 2);
    int radius = mode == 2 ? 3 : 2, count = radius * 2;
    int firstX = int(floor(sx)) - radius + 1;
    int firstY = int(floor(sy)) - radius + 1;
    float sumX = 0.0f, sumY = 0.0f, total = 0.0f;
    for (int i = 0; i < count; ++i) sumX += reconstructionWeight(sx - float(firstX + i), mode);
    for (int j = 0; j < count; ++j) sumY += reconstructionWeight(sy - float(firstY + j), mode);
    for (int j = 0; j < count; ++j) {
        float wy = reconstructionWeight(sy - float(firstY + j), mode);
        int py = reconstructionIndex(firstY + j, height, p.edgeMode);
        for (int i = 0; i < count; ++i) {
            float wx = reconstructionWeight(sx - float(firstX + i), mode);
            int px = reconstructionIndex(firstX + i, width, p.edgeMode);
            total += wx * wy * src[py * stride + px * 4 + channel];
        }
    }
    float normalization = sumX * sumY;
    return abs(normalization) > 1.0e-8f ? total / normalization : 0.0f;
}

static inline float4 reconstructedRGBA(device const float* src, float sx, float sy,
                                        int width, int height, int stride,
                                        constant RenderParams& p) {
    if (p.reconstruction == 0)
        return bilinearSample(src, sx, sy, width, height, stride, p.edgeMode);
    return float4(reconstructedChannel(src, sx, sy, width, height, stride, 0, p),
                  reconstructedChannel(src, sx, sy, width, height, stride, 1, p),
                  reconstructedChannel(src, sx, sy, width, height, stride, 2, p),
                  reconstructedChannel(src, sx, sy, width, height, stride, 3, p));
}

static inline float vignetteGain(float r2, constant RenderParams& p) {
    return 1.0f + r2 * (p.k0 + r2 * (p.k1 + r2 * (p.k2 + r2 * (p.k3 + r2 * p.k4))));
}

static inline float2 displayToRawNormalized(float2 uv, int orientation) {
    if (orientation == 2) return float2(1.0f - uv.x, uv.y);
    if (orientation == 3) return 1.0f - uv;
    if (orientation == 4) return float2(uv.x, 1.0f - uv.y);
    if (orientation == 5) return uv.yx;
    if (orientation == 6) return float2(uv.y, 1.0f - uv.x);
    if (orientation == 7) return 1.0f - uv.yx;
    if (orientation == 8) return float2(1.0f - uv.y, uv.x);
    return uv;
}

static inline float dngGainMapGain(device const float* gainMap, float x, float y,
                                   int channel, int width, int height,
                                   constant RenderParams& p) {
    if (p.gainMapPointsV <= 0 || p.gainMapPointsH <= 0) return 1.0f;
    float2 uv = float2(x / max(float(width - 1), 1.0f),
                       y / max(float(height - 1), 1.0f));
    float2 raw = displayToRawNormalized(uv, p.gainMapOrientation);
    float rawX = p.gainMapCropX + raw.x * max(p.gainMapCropWidth - 1.0f, 0.0f);
    float rawY = p.gainMapCropY + raw.y * max(p.gainMapCropHeight - 1.0f, 0.0f);
    float col = clamp(((rawX + 0.5f) / p.gainMapActiveWidth - p.gainMapOriginH) /
                      p.gainMapSpacingH, 0.0f, float(p.gainMapPointsH - 1));
    float row = clamp(((rawY + 0.5f) / p.gainMapActiveHeight - p.gainMapOriginV) /
                      p.gainMapSpacingV, 0.0f, float(p.gainMapPointsV - 1));
    int x0 = int(floor(col)), y0 = int(floor(row));
    int x1 = min(x0 + 1, p.gainMapPointsH - 1), y1 = min(y0 + 1, p.gainMapPointsV - 1);
    int ch = clamp(channel, 0, 2);
    float a = gainMap[(y0 * p.gainMapPointsH + x0) * 3 + ch];
    float b = gainMap[(y0 * p.gainMapPointsH + x1) * 3 + ch];
    float c = gainMap[(y1 * p.gainMapPointsH + x0) * 3 + ch];
    float d = gainMap[(y1 * p.gainMapPointsH + x1) * 3 + ch];
    return mix(mix(a, b, col - float(x0)), mix(c, d, col - float(x0)), row - float(y0));
}

static inline float3 unprojectPoint(float2 v, int projection, float focal) {
    float f = max(abs(focal), 1.0e-6f);
    if (projection == 2) {
        float lon = v.x / f;
        return normalize(float3(sin(lon), v.y / f, cos(lon)));
    }
    if (projection == 3) {
        float lon = v.x / f, lat = v.y / f, cl = cos(lat);
        return float3(cl * sin(lon), sin(lat), cl * cos(lon));
    }
    if (projection == 0) return normalize(float3(v / f, 1.0f));
    float radius = length(v);
    if (radius <= 1.0e-12f) return float3(0.0f, 0.0f, 1.0f);
    float q = radius / f, theta = q;
    if (projection == 4) theta = asin(min(q, 1.0f));
    else if (projection == 5) theta = 2.0f * atan(q * 0.5f);
    else if (projection == 6) theta = 2.0f * asin(min(q * 0.5f, 1.0f));
    else if (projection == 7) theta = asin(clamp(q / 1.47f, -1.0f, 1.0f)) / 0.713f;
    return float3(sin(theta) * v / radius, cos(theta));
}

static inline float2 projectPoint(float3 ray, int projection, float focal) {
    ray = normalize(ray);
    float f = max(abs(focal), 1.0e-6f);
    if (projection == 2) {
        float h = max(length(ray.xz), 1.0e-8f);
        return float2(f * atan2(ray.x, ray.z), f * ray.y / h);
    }
    if (projection == 3)
        return float2(f * atan2(ray.x, ray.z), f * asin(clamp(ray.y, -1.0f, 1.0f)));
    if (projection == 0) {
        if (ray.z <= 1.0e-8f) return float2(1.6e16f);
        return f * ray.xy / ray.z;
    }
    float planar = length(ray.xy);
    if (planar <= 1.0e-12f) return float2(0.0f);
    float theta = atan2(planar, ray.z), radius = f * theta;
    if (projection == 4) radius = f * sin(theta);
    else if (projection == 5) radius = 2.0f * f * tan(theta * 0.5f);
    else if (projection == 6) radius = 2.0f * f * sin(theta * 0.5f);
    else if (projection == 7) radius = 1.47f * f * sin(0.713f * theta);
    return radius * ray.xy / planar;
}

static inline float3 rotateRay(float3 v, float yaw, float pitch, float roll) {
    float cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch);
    float cr = cos(roll), sr = sin(roll);
    float3 a = float3(cy * v.x + sy * v.z, v.y, -sy * v.x + cy * v.z);
    float3 b = float3(a.x, cp * a.y - sp * a.z, sp * a.y + cp * a.z);
    return float3(cr * b.x - sr * b.y, sr * b.x + cr * b.y, b.z);
}

static inline float rawDistortionRatio(float r, constant RenderParams& p) {
    float r2 = r * r;
    if (p.distortionModel == 1) return 1.0f - p.kr0 + p.kr0 * r2;
    if (p.distortionModel == 2) return 1.0f + p.kr0 * r2 + p.kr1 * r2 * r2;
    if (p.distortionModel == 3) {
        float d = 1.0f - p.kr0 - p.kr1 - p.kr2;
        return ((p.kr0 * r + p.kr1) * r + p.kr2) * r + d;
    }
    if (p.distortionModel == 4) {
        if (r <= 1.0e-12f) return 1.0f;
        float t = atan(r), t2 = t * t;
        return t * (((p.kr0 * t2 + p.kr1) * t2 + p.kr2) * t2 + p.kr3) / r;
    }
    return ((p.kr0 * r2 + p.kr1) * r2 + p.kr2) * r2 + p.kr3;
}

static inline float inverseTCARatio(float rd, float b, float c, float v) {
    if (rd <= 1.0e-12f) return 1.0f;
    float ru = rd;
    for (int i = 0; i < 8; ++i) {
        float ru2 = ru * ru;
        float derivative = 3.0f * b * ru2 + 2.0f * c * ru + v;
        if (abs(derivative) < 1.0e-8f) break;
        ru -= (b * ru2 * ru + c * ru2 + v * ru - rd) / derivative;
    }
    return ru > 0.0f ? ru / rd : 1.0f;
}

static inline float2 distortForward(float2 n, constant RenderParams& p) {
    float r2 = dot(n, n);
    float ratio = mix(1.0f, rawDistortionRatio(sqrt(r2), p), p.strength);
    return float2(n.x * ratio + p.strength * (2.0f * p.tangentialP1 * n.x * n.y + p.tangentialP2 * (r2 + 2.0f * n.x * n.x)),
                  n.y * ratio + p.strength * (p.tangentialP1 * (r2 + 2.0f * n.y * n.y) + 2.0f * p.tangentialP2 * n.x * n.y));
}

static inline float2 distortDNG(float2 n, float4 k, float2 tangential, float strength) {
    float r2 = dot(n, n);
    float ratio = mix(1.0f, ((k.x * r2 + k.y) * r2 + k.z) * r2 + k.w, strength);
    return float2(n.x * ratio + strength * (2.0f * tangential.x * n.x * n.y + tangential.y * (r2 + 2.0f * n.x * n.x)),
                  n.y * ratio + strength * (tangential.x * (r2 + 2.0f * n.y * n.y) + 2.0f * tangential.y * n.x * n.y));
}

static inline float strengthGain(float gain, float strength) {
    return exp2(strength * log2(max(gain, 1.0e-6f)));
}

static inline float decodeTransfer(float v, int transfer) {
    if (transfer == 1)
        return v <= 0.02740668f ? v / 10.44426855f
                                : exp2(v / 0.07329248f - 7.0f) - 0.0075f;
    float a = abs(v);
    if (transfer == 2) {
        float l = a <= 0.04045f ? a / 12.92f : pow((a + 0.055f) / 1.055f, 2.4f);
        return copysign(l, v);
    }
    if (transfer == 3) {
        float l = a < 0.081f ? a / 4.5f : pow((a + 0.099f) / 1.099f, 1.0f / 0.45f);
        return copysign(l, v);
    }
    if (transfer >= 4 && transfer <= 6) {
        float gamma = transfer == 4 ? 2.2f : (transfer == 5 ? 2.4f : 2.6f);
        return copysign(pow(a, gamma), v);
    }
    if (transfer == 7) {
        float cut = 0.010591f, la = 5.555556f, lb = 0.052272f;
        float lc = 0.247190f, ld = 0.385537f, le = 5.367655f, lf = 0.092809f;
        return v > le * cut + lf ? (pow(10.0f, (v - ld) / lc) - lb) / la
                                 : (v - lf) / le;
    }
    if (transfer == 8) {
        float la = 2231.82630907f, lb = 0.907135874878f, lc = 0.0928641251222f;
        float s = 0.113597208611f, t = -0.0180569961199f;
        return v >= 0.0f ? (exp2(14.0f * ((v - lc) / lb) + 6.0f) - 64.0f) / la
                         : v * s + t;
    }
    if (transfer == 9) {
        float la = 0.0869287606549f, lb = 0.00549407243226f;
        float lc = 0.530013339229f, d = 8.28360593240f, e = 0.0924657534247f;
        return v < d * 0.005f + e ? (v - e) / d : exp((v - lc) / la) - lb;
    }
    if (transfer == 10) {
        float la = 0.224282f, lb = 155.975327f, c = 0.01f, g = 15.1927f;
        return v < 0.0f ? v / g - c : (pow(10.0f, abs(v) / la) - 1.0f) / lb - c;
    }
    if (transfer == 11)
        return v >= 171.2102946929f / 1023.0f
            ? pow(10.0f, (v * 1023.0f - 420.0f) / 261.5f) * 0.19f - 0.01f
            : (v * 1023.0f - 95.0f) * 0.01125f / (171.2102946929f - 95.0f);
    if (transfer == 12) {
        float offset = 0.092864125f, slope = 0.24136077f, scale = 87.09937546f;
        float x = v < offset ? -(pow(10.0f, (offset - v) / slope) - 1.0f) / scale
                             :  (pow(10.0f, (v - offset) / slope) - 1.0f) / scale;
        return x * 0.9f;
    }
    if (transfer == 13) {
        float x;
        if (v < 0.097465473f)
            x = -(pow(10.0f, (0.12783901f - v) / 0.36726845f) - 1.0f) / 14.98325f;
        else if (v <= 0.15277891f)
            x = (v - 0.12512219f) / 1.9754798f;
        else
            x = (pow(10.0f, (v - 0.12240537f) / 0.36726845f) - 1.0f) / 14.98325f;
        return x * 0.9f;
    }
    if (transfer == 14)
        return v < 0.181f ? (v - 0.125f) / 5.6f
                          : pow(10.0f, (v - 0.598206f) / 0.241514f) - 0.00873f;
    if (transfer == 15) {
        float threshold = (9.72f - 15.0f) / 17.52f;
        return v < threshold ? (exp2(v * 17.52f - 9.72f) - exp2(-16.0f)) * 2.0f
                             : min(exp2(v * 17.52f - 9.72f), 65504.0f);
    }
    if (transfer == 16)
        return v > 0.155251141552511f ? exp2(v * 17.52f - 9.72f)
                                     : (v - 0.0729055341958355f) / 10.5402377416545f;
    if (transfer == 17) {
        float r0 = -0.05641088f, sigma = 47.28711236f;
        float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
        float pt = sigma * (0.01f - r0) * (0.01f - r0);
        if (v >= pt) return exp2((v - delta) / gamma) - beta;
        if (v >= 0.0f) return sqrt(v / sigma) + r0;
        return r0;
    }
    if (transfer == 18) {
        float black = pow(10.0f, (95.0f - 685.0f) / 300.0f);
        return (pow(10.0f, (1023.0f * v - 685.0f) / 300.0f) - black) / (1.0f - black);
    }
    if (transfer == 19) {
        float ha = 0.17883277f, hb = 0.28466892f, hc = 0.55991073f;
        return v <= 0.5f ? copysign(4.0f * v * v, v) / 12.0f
                         : (exp((v - hc) / ha) + hb) / 12.0f;
    }
    if (transfer == 20) {
        float m1 = 2610.0f / 16384.0f, m2 = 2523.0f / 4096.0f * 128.0f;
        float c1 = 3424.0f / 4096.0f, c2 = 2413.0f / 4096.0f * 32.0f;
        float c3 = 2392.0f / 4096.0f * 32.0f;
        float vp = pow(abs(v), 1.0f / m2);
        float numerator = max(vp - c1, 0.0f);
        return copysign(pow(numerator / max(c2 - c3 * vp, 1.0e-10f), 1.0f / m1), v);
    }
    return v;
}

static inline float encodeTransfer(float l, int transfer) {
    if (transfer == 1)
        return l <= 0.00262409f ? l * 10.44426855f
                                : (log2(l + 0.0075f) + 7.0f) * 0.07329248f;
    float a = abs(l);
    if (transfer == 2) {
        float v = a <= 0.0031308f ? 12.92f * a : 1.055f * pow(a, 1.0f / 2.4f) - 0.055f;
        return copysign(v, l);
    }
    if (transfer == 3) {
        float v = a < 0.018f ? 4.5f * a : 1.099f * pow(a, 0.45f) - 0.099f;
        return copysign(v, l);
    }
    if (transfer >= 4 && transfer <= 6) {
        float gamma = transfer == 4 ? 2.2f : (transfer == 5 ? 2.4f : 2.6f);
        return copysign(pow(a, 1.0f / gamma), l);
    }
    if (transfer == 7) {
        float cut = 0.010591f, la = 5.555556f, lb = 0.052272f;
        float lc = 0.247190f, ld = 0.385537f, le = 5.367655f, lf = 0.092809f;
        return l > cut ? lc * log10(la * l + lb) + ld : le * l + lf;
    }
    if (transfer == 8) {
        float la = 2231.82630907f, lb = 0.907135874878f, lc = 0.0928641251222f;
        float s = 0.113597208611f, t = -0.0180569961199f;
        return l >= t ? (log2(la * l + 64.0f) - 6.0f) / 14.0f * lb + lc : (l - t) / s;
    }
    if (transfer == 9) {
        float la = 0.0869287606549f, lb = 0.00549407243226f;
        float lc = 0.530013339229f, d = 8.28360593240f, e = 0.0924657534247f;
        return l < 0.005f ? d * l + e : la * log(l + lb) + lc;
    }
    if (transfer == 10) {
        float la = 0.224282f, lb = 155.975327f, c = 0.01f, g = 15.1927f;
        float x = l + c;
        return x < 0.0f ? x * g : la * log10(x * lb + 1.0f);
    }
    if (transfer == 11)
        return l >= 0.01125f
            ? (420.0f + log10((l + 0.01f) / 0.19f) * 261.5f) / 1023.0f
            : (l * (171.2102946929f - 95.0f) / 0.01125f + 95.0f) / 1023.0f;
    if (transfer == 12) {
        float offset = 0.092864125f, slope = 0.24136077f, scale = 87.09937546f;
        float x = l / 0.9f;
        return x < 0.0f ? -(slope * log10(-x * scale + 1.0f) - offset)
                        :   slope * log10( x * scale + 1.0f) + offset;
    }
    if (transfer == 13) {
        float x = l / 0.9f;
        if (x < -0.014f) return -0.36726845f * log10(-x * 14.98325f + 1.0f) + 0.12783901f;
        if (x <= 0.014f) return 1.9754798f * x + 0.12512219f;
        return 0.36726845f * log10(x * 14.98325f + 1.0f) + 0.12240537f;
    }
    if (transfer == 14)
        return l < 0.01f ? 5.6f * l + 0.125f
                         : 0.241514f * log10(l + 0.00873f) + 0.598206f;
    if (transfer == 15) {
        if (l < 0.0f) return (-16.0f + 9.72f) / 17.52f;
        if (l < exp2(-15.0f)) return (log2(exp2(-16.0f) + l * 0.5f) + 9.72f) / 17.52f;
        return (log2(l) + 9.72f) / 17.52f;
    }
    if (transfer == 16)
        return l <= 0.0078125f ? 10.5402377416545f * l + 0.0729055341958355f
                              : (log2(l) + 9.72f) / 17.52f;
    if (transfer == 17) {
        float r0 = -0.05641088f, sigma = 47.28711236f;
        float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
        if (l >= 0.01f) return gamma * log2(l + beta) + delta;
        if (l >= r0) return sigma * (l - r0) * (l - r0);
        return 0.0f;
    }
    if (transfer == 18) {
        float black = pow(10.0f, (95.0f - 685.0f) / 300.0f);
        return (685.0f + 300.0f * log10(max(l * (1.0f - black) + black, 1.0e-10f))) / 1023.0f;
    }
    if (transfer == 19) {
        float ha = 0.17883277f, hb = 0.28466892f, hc = 0.55991073f;
        float e = 12.0f * l;
        return e <= 1.0f ? 0.5f * copysign(sqrt(abs(e)), e) : ha * log(e - hb) + hc;
    }
    if (transfer == 20) {
        float m1 = 2610.0f / 16384.0f, m2 = 2523.0f / 4096.0f * 128.0f;
        float c1 = 3424.0f / 4096.0f, c2 = 2413.0f / 4096.0f * 32.0f;
        float c3 = 2392.0f / 4096.0f * 32.0f;
        float yp = pow(abs(l), m1);
        return copysign(pow((c1 + c2 * yp) / (1.0f + c3 * yp), m2), l);
    }
    return l;
}

static inline float sampleVignetted(device const float* src, float sx, float sy,
                                    int width, int height, int stride, int edgeMode,
                                    int channel, float cx, float cy, float maxRadius,
                                    constant RenderParams& p,
                                    device const float* gainMap) {
    if (edgeMode == 0 && (sx < 0.0f || sx > float(width - 1) || sy < 0.0f || sy > float(height - 1)))
        return 0.0f;
    int mode = clamp(p.reconstruction, 0, 2);
    int radius = mode == 2 ? 3 : (mode == 1 ? 2 : 1), count = radius * 2;
    int firstX = int(floor(sx)) - radius + 1;
    int firstY = int(floor(sy)) - radius + 1;
    float sumX = 0.0f, sumY = 0.0f, linear = 0.0f;
    for (int i = 0; i < count; ++i) sumX += reconstructionWeight(sx - float(firstX + i), mode);
    for (int j = 0; j < count; ++j) sumY += reconstructionWeight(sy - float(firstY + j), mode);
    for (int j = 0; j < count; ++j) {
        float wy = reconstructionWeight(sy - float(firstY + j), mode);
        int py = reconstructionIndex(firstY + j, height, edgeMode);
        for (int i = 0; i < count; ++i) {
            float wx = reconstructionWeight(sx - float(firstX + i), mode);
            int px = reconstructionIndex(firstX + i, width, edgeMode);
            float2 d = float2(float(px) - cx, float(py) - cy);
            float gain;
            if (p.vignetteModel == 2) {
                float r2 = dot(d, d) / max(maxRadius * maxRadius, 1.0e-6f);
                gain = dngGainMapGain(gainMap, float(px), float(py), channel, width, height, p) *
                       vignetteGain(r2, p);
            }
            else if (p.vignetteModel == 1) {
                float r2 = dot(d, d) * p.vignetteNormScale * p.vignetteNormScale;
                gain = 1.0f / max(1.0f + r2 * (p.k0 + r2 * (p.k1 + r2 * p.k2)), 1.0e-6f);
            } else
                gain = vignetteGain(dot(d, d) / (maxRadius * maxRadius), p);
            float encoded = src[py * stride + px * 4 + channel];
            linear += wx * wy * decodeTransfer(encoded, p.inputTransfer) *
                      strengthGain(gain, p.strength);
        }
    }
    float normalization = sumX * sumY;
    linear = abs(normalization) > 1.0e-8f ? linear / normalization : 0.0f;
    return encodeTransfer(linear, p.inputTransfer);
}

kernel void lensCorrectionKernel(
    device const float*           src     [[buffer(0)]],
    device float*                 dst     [[buffer(1)]],
    constant RenderParams& params [[buffer(2)]],
    device const float* gainMap   [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    int width  = params.width;
    int height = params.height;

    if (int(gid.x) >= width || int(gid.y) >= height)
        return;

    if (params.strength <= 0.0f ||
        (!params.enableLens && !params.enableVignette && !params.enableTCA &&
         !params.enableGeometry && !params.enableCreativeTCA)) {
        int srcIndex = int(gid.y) * params.srcStrideFloats + int(gid.x) * 4;
        int dstIndex = int(gid.y) * params.dstStrideFloats + int(gid.x) * 4;
        dst[dstIndex] = src[srcIndex];
        dst[dstIndex + 1] = src[srcIndex + 1];
        dst[dstIndex + 2] = src[srcIndex + 2];
        dst[dstIndex + 3] = src[srcIndex + 3];
        return;
    }

    float cx = params.centerX * float(width - 1);
    float cy = params.centerY * float(height - 1);
    float max_r = max(max(length(float2(cx, cy)), length(float2(float(width - 1) - cx, cy))),
                      max(length(float2(cx, float(height - 1) - cy)),
                          length(float2(float(width - 1) - cx, float(height - 1) - cy))));

    float dx = float(gid.x) - cx;
    float dy = float(gid.y) - cy;
    float norm = params.coordinateScale > 0.0f ? params.coordinateScale : 1.0f / max(max_r, 1.0e-6f);
    float scaleFactor = params.distortionDirection == 0
        ? 1.0f / max(params.imageScale, 1.0e-6f) : params.imageScale;
    float2 mapped = float2(dx, dy) * scaleFactor * norm;
    if (params.enableGeometry && params.projectionFocal > 0.0f) {
        int fromProjection = params.distortionDirection == 0 ? params.targetProjection : params.sourceProjection;
        int toProjection = params.distortionDirection == 0 ? params.sourceProjection : params.targetProjection;
        float direction = params.distortionDirection == 0 ? 1.0f : -1.0f;
        float3 ray = unprojectPoint(mapped, fromProjection, params.projectionFocal);
        ray = rotateRay(ray, direction * params.perspectiveYaw * params.strength,
                        direction * params.perspectivePitch * params.strength,
                        direction * params.perspectiveRoll * params.strength);
        float2 projected = projectPoint(ray, toProjection, params.projectionFocal);
        mapped = mix(mapped, projected, params.strength);
    }
    float2 beforeDistortion = mapped;
    if (params.enableLens) {
        if (params.distortionDirection == 0) mapped = distortForward(mapped, params);
        else {
            float2 target = mapped;
            for (int i = 0; i < 10; ++i) mapped += 0.75f * (target - distortForward(mapped, params));
        }
    }
    float src_x = cx + mapped.x / norm;
    float src_y = cy + mapped.y / norm;

    float4 sampled;
    float red_src_x = src_x, red_src_y = src_y;
    float blue_src_x = src_x, blue_src_y = src_y;
    bool sourceVignette = params.enableVignette && params.distortionDirection == 0;
    if (params.enableTCA || params.enableCreativeTCA) {
        if (params.enableTCA) {
          float edgeRadiusPx = 1.0f / norm;
          if (params.tcaModel == 2) {
            float2 redMap = distortDNG(beforeDistortion,
                float4(params.planeR0, params.planeR1, params.planeR2, params.planeR3),
                float2(params.planeRP1, params.planeRP2), params.strength);
            float2 blueMap = distortDNG(beforeDistortion,
                float4(params.planeB0, params.planeB1, params.planeB2, params.planeB3),
                float2(params.planeBP1, params.planeBP2), params.strength);
            if (params.distortionDirection != 0) {
                float2 redTarget = beforeDistortion, blueTarget = beforeDistortion;
                float4 redK = float4(params.planeR0, params.planeR1, params.planeR2, params.planeR3);
                float4 blueK = float4(params.planeB0, params.planeB1, params.planeB2, params.planeB3);
                float2 redT = float2(params.planeRP1, params.planeRP2);
                float2 blueT = float2(params.planeBP1, params.planeBP2);
                redMap = redTarget; blueMap = blueTarget;
                for (int i = 0; i < 10; ++i) {
                    redMap += 0.75f * (redTarget - distortDNG(redMap, redK, redT, params.strength));
                    blueMap += 0.75f * (blueTarget - distortDNG(blueMap, blueK, blueT, params.strength));
                }
            }
            redMap *= 1.0f + params.strength * params.tcaRedEdgeShift / max(edgeRadiusPx, 1.0f);
            blueMap *= 1.0f + params.strength * params.tcaBlueEdgeShift / max(edgeRadiusPx, 1.0f);
            red_src_x = cx + redMap.x / norm; red_src_y = cy + redMap.y / norm;
            blue_src_x = cx + blueMap.x / norm; blue_src_y = cy + blueMap.y / norm;
          } else {
            float r = length(mapped);
            float redFine = params.tcaRedEdgeShift / max(edgeRadiusPx, 1.0f);
            float blueFine = params.tcaBlueEdgeShift / max(edgeRadiusPx, 1.0f);
            float redFactor, blueFactor;
            if (params.distortionDirection != 0) {
                redFactor = params.tcaModel == 1
                    ? inverseTCARatio(r, params.tcaBr, params.tcaCr, params.tcaVr + redFine)
                    : 1.0f / max(params.tcaKr + redFine, 1.0e-8f);
                blueFactor = params.tcaModel == 1
                    ? inverseTCARatio(r, params.tcaBb, params.tcaCb, params.tcaVb + blueFine)
                    : 1.0f / max(params.tcaKb + blueFine, 1.0e-8f);
            } else {
                redFactor = (params.tcaModel == 1
                    ? params.tcaBr * r * r + params.tcaCr * r + params.tcaVr : params.tcaKr) + redFine;
                blueFactor = (params.tcaModel == 1
                    ? params.tcaBb * r * r + params.tcaCb * r + params.tcaVb : params.tcaKb) + blueFine;
            }
            redFactor = mix(1.0f, redFactor, params.strength);
            blueFactor = mix(1.0f, blueFactor, params.strength);
            red_src_x = cx + mapped.x * redFactor / norm; red_src_y = cy + mapped.y * redFactor / norm;
            blue_src_x = cx + mapped.x * blueFactor / norm; blue_src_y = cy + mapped.y * blueFactor / norm;
          }
        }
        if (params.enableCreativeTCA) {
            float r = length(mapped);
            float redDelta = params.creativeTCAModel == 1
                ? params.creativeTCABr * r * r + params.creativeTCACr * r + params.creativeTCAVr
                : params.creativeTCAKr;
            float blueDelta = params.creativeTCAModel == 1
                ? params.creativeTCABb * r * r + params.creativeTCACb * r + params.creativeTCAVb
                : params.creativeTCAKb;
            red_src_x = cx + (red_src_x - cx) * (1.0f + params.strength * redDelta);
            red_src_y = cy + (red_src_y - cy) * (1.0f + params.strength * redDelta);
            blue_src_x = cx + (blue_src_x - cx) * (1.0f + params.strength * blueDelta);
            blue_src_y = cy + (blue_src_y - cy) * (1.0f + params.strength * blueDelta);
        }
        const float4 green = reconstructedRGBA(src, src_x, src_y, width, height,
                                               params.srcStrideFloats, params);
        if (sourceVignette) {
            sampled = float4(
                sampleVignetted(src, red_src_x, red_src_y, width, height, params.srcStrideFloats, params.edgeMode, 0, cx, cy, max_r, params, gainMap),
                sampleVignetted(src, src_x, src_y, width, height, params.srcStrideFloats, params.edgeMode, 1, cx, cy, max_r, params, gainMap),
                sampleVignetted(src, blue_src_x, blue_src_y, width, height, params.srcStrideFloats, params.edgeMode, 2, cx, cy, max_r, params, gainMap),
                green.a);
        } else {
            const float4 red = reconstructedRGBA(src, red_src_x, red_src_y,
                                                 width, height, params.srcStrideFloats, params);
            const float4 blue = reconstructedRGBA(src, blue_src_x, blue_src_y,
                                                  width, height, params.srcStrideFloats, params);
            sampled = float4(red.r, green.g, blue.b, green.a);
        }
    } else {
        const float4 base = reconstructedRGBA(src, src_x, src_y, width, height,
                                              params.srcStrideFloats, params);
        sampled = sourceVignette
            ? float4(sampleVignetted(src, src_x, src_y, width, height, params.srcStrideFloats, params.edgeMode, 0, cx, cy, max_r, params, gainMap),
                     sampleVignetted(src, src_x, src_y, width, height, params.srcStrideFloats, params.edgeMode, 1, cx, cy, max_r, params, gainMap),
                     sampleVignetted(src, src_x, src_y, width, height, params.srcStrideFloats, params.edgeMode, 2, cx, cy, max_r, params, gainMap), base.a)
            : base;
    }

    if (params.enableVignette && params.distortionDirection != 0) {
        float2 d = float2(float(gid.x) - cx, float(gid.y) - cy);
        float3 correctionGain;
        if (params.vignetteModel == 2) {
            correctionGain = float3(
                dngGainMapGain(gainMap, float(gid.x), float(gid.y), 0, width, height, params),
                dngGainMapGain(gainMap, float(gid.x), float(gid.y), 1, width, height, params),
                dngGainMapGain(gainMap, float(gid.x), float(gid.y), 2, width, height, params));
            float manualGain = vignetteGain(dot(d, d) / (max_r * max_r), params);
            correctionGain *= manualGain;
        } else if (params.vignetteModel == 1) {
            float r2 = dot(d, d) * params.vignetteNormScale * params.vignetteNormScale;
            correctionGain = float3(1.0f / max(1.0f + r2 * (params.k0 + r2 * (params.k1 + r2 * params.k2)), 1.0e-6f));
        } else {
            correctionGain = float3(vignetteGain(dot(d, d) / (max_r * max_r), params));
        }
        float3 reverseGain = float3(strengthGain(1.0f / max(correctionGain.r, 1.0e-6f), params.strength),
                                    strengthGain(1.0f / max(correctionGain.g, 1.0e-6f), params.strength),
                                    strengthGain(1.0f / max(correctionGain.b, 1.0e-6f), params.strength));
        sampled.rgb = float3(
            encodeTransfer(decodeTransfer(sampled.r, params.inputTransfer) * reverseGain.r, params.inputTransfer),
            encodeTransfer(decodeTransfer(sampled.g, params.inputTransfer) * reverseGain.g, params.inputTransfer),
            encodeTransfer(decodeTransfer(sampled.b, params.inputTransfer) * reverseGain.b, params.inputTransfer));
    }

    int dstIdx = int(gid.y) * params.dstStrideFloats + int(gid.x) * 4;
    dst[dstIdx + 0] = sampled.r;
    dst[dstIdx + 1] = sampled.g;
    dst[dstIdx + 2] = sampled.b;
    dst[dstIdx + 3] = sampled.a;
}
)";

static id<MTLComputePipelineState> g_lensCorrectionPipeline = nil;
static id<MTLDevice> g_cachedDevice = nil;

extern "C" void RunMetalKernel(
    void* cmdQueue,
    const void* srcBuffer,
    void* dstBuffer,
    const RenderParams* params,
    const float* gainMap,
    size_t gainMapCount)
{
    @autoreleasepool {
        if (!params) return;
        id<MTLCommandQueue> commandQueue = (__bridge id<MTLCommandQueue>)cmdQueue;
        id<MTLBuffer> srcMTLBuffer       = (__bridge id<MTLBuffer>)((void*)srcBuffer);
        id<MTLBuffer> dstMTLBuffer       = (__bridge id<MTLBuffer>)dstBuffer;

        id<MTLDevice> device = [commandQueue device];

        if (g_lensCorrectionPipeline == nil || g_cachedDevice != device) {
            NSError* error = nil;
            NSString* source = [NSString stringWithUTF8String:kLensCorrectionKernelSource];
            id<MTLLibrary> library = [device newLibraryWithSource:source
                                                         options:nil
                                                           error:&error];
            if (!library) {
                NSLog(@"[lenscorrect-ofx] Metal shader compilation failed: %@",
                      [error localizedDescription]);
                return;
            }

            id<MTLFunction> function = [library newFunctionWithName:@"lensCorrectionKernel"];
            if (!function) {
                NSLog(@"[lenscorrect-ofx] Metal function 'lensCorrectionKernel' not found.");
                return;
            }

            g_lensCorrectionPipeline = [device newComputePipelineStateWithFunction:function
                                                                            error:&error];
            if (!g_lensCorrectionPipeline) {
                NSLog(@"[lenscorrect-ofx] Metal pipeline creation failed: %@",
                      [error localizedDescription]);
                return;
            }
            g_cachedDevice = device;
        }

        id<MTLCommandBuffer> commandBuffer = [commandQueue commandBuffer];
        id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];

        [encoder setComputePipelineState:g_lensCorrectionPipeline];
        [encoder setBuffer:srcMTLBuffer offset:0 atIndex:0];
        [encoder setBuffer:dstMTLBuffer offset:0 atIndex:1];
        [encoder setBytes:params length:sizeof(*params) atIndex:2];
        const float identityGain[3] = {1.0f, 1.0f, 1.0f};
        const float* gainBytes = gainMap && gainMapCount ? gainMap : identityGain;
        const size_t gainBytesCount = gainMap && gainMapCount ? gainMapCount : 3;
        id<MTLBuffer> gainBuffer = [device newBufferWithBytes:gainBytes
                                                      length:gainBytesCount * sizeof(float)
                                                     options:MTLResourceStorageModeShared];
        [encoder setBuffer:gainBuffer offset:0 atIndex:3];

        MTLSize threadsPerGroup = MTLSizeMake(16, 16, 1);
        MTLSize numGroups = MTLSizeMake(
            (params->width  + 15) / 16,
            (params->height + 15) / 16,
            1
        );

        [encoder dispatchThreadgroups:numGroups threadsPerThreadgroup:threadsPerGroup];
        [encoder endEncoding];

        [commandBuffer commit];
    }
}
