#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <filesystem>
#include <initializer_list>

#include "ofxCore.h"
#include "ofxImageEffect.h"
#include "ofxMemory.h"
#include "ofxMessage.h"
#include "ofxMultiThread.h"
#include "ofxParam.h"
#include "ofxProperty.h"

#include "CorrectionMath.h"
#include "MetalKernel.h"
#define kOfxImageEffectPropSrcFilePath "OfxImageEffectPropSrcFilePath"
#include "Match.h"
#define kPluginIdentifier "local.photo.autolens"
#define kPluginName tr("Auto Lens", "Auto Lens 自动镜头校正")
#define kPluginGrouping "Photo"
#define kPluginVersionMajor 1
#define kPluginVersionMinor 0
struct LensCorrectorInstanceData {
    OfxImageClipHandle sourceClip, outputClip;
    OfxParamHandle master, lens, vignette, vignetteAmount, gamma;
    PhotoCache cache;
};
#ifndef kOfxImageEffectPropCPURenderSupported
#define kOfxImageEffectPropCPURenderSupported "OfxImageEffectPropCPURenderSupported"
#endif
#ifndef kOfxImageEffectPropMetalRenderSupported
#define kOfxImageEffectPropMetalRenderSupported "OfxImageEffectPropMetalRenderSupported"
#endif
#ifndef kOfxImageEffectPropMetalEnabled
#define kOfxImageEffectPropMetalEnabled "OfxImageEffectPropMetalEnabled"
#endif
#ifndef kOfxImageEffectPropMetalCommandQueue
#define kOfxImageEffectPropMetalCommandQueue "OfxImageEffectPropMetalCommandQueue"
#endif
#ifndef kOfxImageEffectPropCudaRenderSupported
#define kOfxImageEffectPropCudaRenderSupported "OfxImageEffectPropCudaRenderSupported"
#endif
#ifndef kOfxImageEffectPropCudaEnabled
#define kOfxImageEffectPropCudaEnabled "OfxImageEffectPropCudaEnabled"
#endif
#ifndef kOfxImageEffectPropOpenCLRenderSupported
#define kOfxImageEffectPropOpenCLRenderSupported "OfxImageEffectPropOpenCLRenderSupported"
#endif
#ifndef kOfxImageEffectPropOpenCLEnabled
#define kOfxImageEffectPropOpenCLEnabled "OfxImageEffectPropOpenCLEnabled"
#endif
static OfxHost *gHost = nullptr;
static OfxImageEffectSuiteV1 *gEffectSuite = nullptr;
static OfxPropertySuiteV1 *gPropSuite = nullptr;
static OfxParameterSuiteV1 *gParamSuite = nullptr;
static OfxMemorySuiteV1 *gMemorySuite = nullptr;
static OfxMultiThreadSuiteV1 *gThreadSuite = nullptr;
static OfxMessageSuiteV1 *gMessageSuite = nullptr;

static LensCorrectorInstanceData *getInstanceData(OfxImageEffectHandle effect) {
    OfxPropertySetHandle effectProps;
    gEffectSuite->getPropertySet(effect, &effectProps);

    LensCorrectorInstanceData *data = nullptr;
    gPropSuite->propGetPointer(effectProps, kOfxPropInstanceData, 0, (void **)&data);
    return data;
}

static void defineBoolParam(OfxParamSetHandle paramSet, const char *name, const char *label, int defaultVal,
                            const char *parentGroup, bool initiallySecret = false) {
    OfxPropertySetHandle props;
    gParamSuite->paramDefine(paramSet, kOfxParamTypeBoolean, name, &props);

    gPropSuite->propSetString(props, kOfxPropLabel, 0, label);
    gPropSuite->propSetInt(props, kOfxParamPropDefault, 0, defaultVal);
    gPropSuite->propSetInt(props, kOfxParamPropAnimates, 0, 0);
    gPropSuite->propSetInt(props, kOfxParamPropPersistent, 0, 1);
    gPropSuite->propSetInt(props, kOfxParamPropSecret, 0, initiallySecret ? 1 : 0);

    if (parentGroup) {
        gPropSuite->propSetString(props, kOfxParamPropParent, 0, parentGroup);
    }
}

static void definePercentParam(OfxParamSetHandle paramSet, const char *name, const char *label, double defaultVal) {
    OfxPropertySetHandle props;
    gParamSuite->paramDefine(paramSet, kOfxParamTypeDouble, name, &props);
    gPropSuite->propSetString(props, kOfxParamPropDoubleType, 0, kOfxParamDoubleTypePlain);
    gPropSuite->propSetString(props, kOfxPropLabel, 0, label);
    gPropSuite->propSetDouble(props, kOfxParamPropDefault, 0, defaultVal);
    gPropSuite->propSetDouble(props, kOfxParamPropMin, 0, 0);
    gPropSuite->propSetDouble(props, kOfxParamPropMax, 0, 100);
    gPropSuite->propSetDouble(props, kOfxParamPropDisplayMin, 0, 0);
    gPropSuite->propSetDouble(props, kOfxParamPropDisplayMax, 0, 100);
    gPropSuite->propSetDouble(props, kOfxParamPropIncrement, 0, 1);
    gPropSuite->propSetInt(props, kOfxParamPropDigits, 0, 0);
    gPropSuite->propSetInt(props, kOfxParamPropAnimates, 0, 0);
    gPropSuite->propSetInt(props, kOfxParamPropPersistent, 0, 1);
}

static void definePushButtonParam(OfxParamSetHandle paramSet, const char *name, const char *label,
                                  const char *parentGroup) {
    OfxPropertySetHandle props;
    gParamSuite->paramDefine(paramSet, kOfxParamTypePushButton, name, &props);

    gPropSuite->propSetString(props, kOfxPropLabel, 0, label);
    gPropSuite->propSetInt(props, kOfxParamPropPersistent, 0, 0);

    if (parentGroup) {
        gPropSuite->propSetString(props, kOfxParamPropParent, 0, parentGroup);
    }
}

static void defineChoiceParam(OfxParamSetHandle paramSet, const char *name, const char *label,
                              int defaultIndex, const char *const *options, int numOptions,
                              const char *parentGroup, bool initiallySecret = false, bool persistent = true) {
    OfxPropertySetHandle props;
    gParamSuite->paramDefine(paramSet, kOfxParamTypeChoice, name, &props);

    gPropSuite->propSetString(props, kOfxPropLabel, 0, label);
    gPropSuite->propSetInt(props, kOfxParamPropDefault, 0, defaultIndex);
    for (int i = 0; i < numOptions; i++) {
        gPropSuite->propSetString(props, kOfxParamPropChoiceOption, i, options[i]);
    }
    gPropSuite->propSetInt(props, kOfxParamPropAnimates, 0, 0);
    gPropSuite->propSetInt(props, kOfxParamPropSecret, 0, initiallySecret ? 1 : 0);
    gPropSuite->propSetInt(props, kOfxParamPropPersistent, 0, persistent ? 1 : 0);

    if (parentGroup) {
        gPropSuite->propSetString(props, kOfxParamPropParent, 0, parentGroup);
    }
}

static inline int reconstructionIndex(int value, int size, int edgeMode) {
    if (edgeMode == 2) {
        if (size <= 1)
            return 0;
        const int period = 2 * (size - 1);
        value %= period;
        if (value < 0)
            value += period;
        return value < size ? value : period - value;
    }
    return std::clamp(value, 0, size - 1);
}

template <typename Fetch>
static inline float reconstructSample(float sx, float sy, int width, int height, int edgeMode,
                                      int reconstruction, Fetch fetch) {
    if (edgeMode == 0 && (sx < 0.0f || sx > float(width - 1) || sy < 0.0f || sy > float(height - 1)))
        return 0.0f;
    reconstruction = std::clamp(reconstruction, 0, 2);
    const int radius = reconstruction == 2 ? 3 : (reconstruction == 1 ? 2 : 1);
    const int count = radius * 2;
    const int firstX = int(std::floor(sx)) - radius + 1;
    const int firstY = int(std::floor(sy)) - radius + 1;
    float total = 0.0f, sumX = 0.0f, sumY = 0.0f;
    for (int i = 0; i < count; ++i)
        sumX += correctionmath::reconstructionWeight(sx - float(firstX + i), reconstruction);
    for (int j = 0; j < count; ++j)
        sumY += correctionmath::reconstructionWeight(sy - float(firstY + j), reconstruction);
    for (int j = 0; j < count; ++j) {
        const float wy = correctionmath::reconstructionWeight(sy - float(firstY + j), reconstruction);
        const int py = reconstructionIndex(firstY + j, height, edgeMode);
        for (int i = 0; i < count; ++i) {
            const float wx = correctionmath::reconstructionWeight(sx - float(firstX + i), reconstruction);
            const int px = reconstructionIndex(firstX + i, width, edgeMode);
            total += wx * wy * fetch(px, py);
        }
    }
    const float normalization = sumX * sumY;
    return std::abs(normalization) > 1.0e-8f ? total / normalization : 0.0f;
}

static inline float sampleChannel(const float *src, float sx, float sy, int width, int height, int srcStride,
                                  int nComps, int ch, int edgeMode, int reconstruction) {
    return reconstructSample(sx, sy, width, height, edgeMode, reconstruction,
                             [&](int px, int py) { return src[py * srcStride + px * nComps + ch]; });
}

// Mirrors sampleVignetted in MetalKernel.mm: resample encoded, apply the gain in linear light.
static inline float sampleChannelVignette(const float *src, float sx, float sy, int width, int height,
                                          int srcStride, int nComps, int ch, int edgeMode, float cx, float cy,
                                          float maxR, const RenderParams &p, const float *gainMap) {
    if (edgeMode == 0 && (sx < 0.0f || sx > float(width - 1) || sy < 0.0f || sy > float(height - 1)))
        return 0.0f;
    const float encoded =
        sampleChannel(src, sx, sy, width, height, srcStride, nComps, ch, edgeMode, p.reconstruction);
    float gain = correctionmath::profileVignetteGain(sx - cx, sy - cy, maxR, p);
    if (p.vignetteModel == 2)
        gain *= correctionmath::dngGainMapGain(sx, sy, width, height, ch, p, gainMap);
    gain = correctionmath::strengthGain(gain, p.strength * p.vignetteStrength);
    return correctionmath::encode(correctionmath::decode(encoded, p.inputTransfer) * gain, p.inputTransfer);
}

static void renderCPU(const float *srcPixels, float *dstPixels, int width, int height, int nComps,
                      const OfxRectI &renderWindow, const RenderParams &p, const float *gainMap) {
    float cx = p.centerX * (width - 1);
    float cy = p.centerY * (height - 1);
    float maxR = 0.0f;
    for (float px : {0.0f, float(width - 1)})
        for (float py : {0.0f, float(height - 1)})
            maxR = std::max(maxR, std::hypot(px - cx, py - cy));

    const int dstStride = p.dstStrideFloats;
    const int srcStride = p.srcStrideFloats;

    for (int y = renderWindow.y1; y < renderWindow.y2; ++y) {
        for (int x = renderWindow.x1; x < renderWindow.x2; ++x) {

            if (p.strength <= 0.0f || (!p.enableLens && !p.enableVignette && !p.enableTCA &&
                                       !p.enableGeometry && !p.enableCreativeTCA)) {
                const float *srcPix = srcPixels + y * srcStride + x * nComps;
                float *dstPix = dstPixels + y * dstStride + x * nComps;
                for (int ch = 0; ch < nComps; ++ch)
                    dstPix[ch] = srcPix[ch];
                continue;
            }

            const correctionmath::ChannelCoordinates coordinates =
                correctionmath::composeCoordinates(float(x), float(y), cx, cy, maxR, p);
            float pixel[4] = {0.0f, 0.0f, 0.0f, 1.0f};
            const float channelX[3] = {coordinates.redX, coordinates.greenX, coordinates.blueX};
            const float channelY[3] = {coordinates.redY, coordinates.greenY, coordinates.blueY};
            const bool sourceVignette = p.enableVignette && p.distortionDirection == 0;
            if (nComps > 0)
                pixel[0] = sourceVignette ? sampleChannelVignette(srcPixels, channelX[0], channelY[0], width,
                                                                  height, srcStride, nComps, 0, p.edgeMode,
                                                                  cx, cy, maxR, p, gainMap)
                                          : sampleChannel(srcPixels, channelX[0], channelY[0], width, height,
                                                          srcStride, nComps, 0, p.edgeMode, p.reconstruction);
            if (nComps > 1)
                pixel[1] = sourceVignette ? sampleChannelVignette(srcPixels, channelX[1], channelY[1], width,
                                                                  height, srcStride, nComps, 1, p.edgeMode,
                                                                  cx, cy, maxR, p, gainMap)
                                          : sampleChannel(srcPixels, channelX[1], channelY[1], width, height,
                                                          srcStride, nComps, 1, p.edgeMode, p.reconstruction);
            if (nComps > 2)
                pixel[2] = sourceVignette ? sampleChannelVignette(srcPixels, channelX[2], channelY[2], width,
                                                                  height, srcStride, nComps, 2, p.edgeMode,
                                                                  cx, cy, maxR, p, gainMap)
                                          : sampleChannel(srcPixels, channelX[2], channelY[2], width, height,
                                                          srcStride, nComps, 2, p.edgeMode, p.reconstruction);
            if (nComps > 3)
                pixel[3] = sampleChannel(srcPixels, channelX[1], channelY[1], width, height, srcStride,
                                         nComps, 3, p.edgeMode, p.reconstruction);

            if (p.enableVignette && p.distortionDirection != 0) {
                for (int ch = 0; ch < std::min(nComps, 3); ++ch) {
                    float correctionGain = correctionmath::profileVignetteGain(x - cx, y - cy, maxR, p);
                    if (p.vignetteModel == 2)
                        correctionGain *=
                            correctionmath::dngGainMapGain(float(x), float(y), width, height, ch, p, gainMap);
                    const float reverseGain =
                        correctionmath::strengthGain(1.0f / std::max(correctionGain, 1.0e-6f), p.strength);
                    pixel[ch] = correctionmath::applyLinearGain(pixel[ch], reverseGain, p.inputTransfer);
                }
            }

            float *dstPix = dstPixels + y * dstStride + x * nComps;
            for (int ch = 0; ch < nComps; ++ch) {
                dstPix[ch] = pixel[ch];
            }
        }
    }
}

static OfxStatus actionLoad(void) { return kOfxStatOK; }

static OfxStatus actionUnload(void) { return kOfxStatOK; }

static OfxStatus actionDescribe(OfxImageEffectHandle effect) {
    OfxPropertySetHandle props;
    gEffectSuite->getPropertySet(effect, &props);

    gPropSuite->propSetString(props, kOfxPropLabel, 0, kPluginName);
    gPropSuite->propSetString(props, kOfxImageEffectPluginPropGrouping, 0, kPluginGrouping);

    gPropSuite->propSetString(props, kOfxImageEffectPropSupportedContexts, 0, kOfxImageEffectContextFilter);

    gPropSuite->propSetString(props, kOfxImageEffectPropSupportedPixelDepths, 0, kOfxBitDepthFloat);

    gPropSuite->propSetString(props, kOfxImageEffectPluginRenderThreadSafety, 0,
                              kOfxImageEffectRenderFullySafe);

    gPropSuite->propSetInt(props, kOfxImageEffectPropSupportsTiles, 0, 0);

    gPropSuite->propSetInt(props, kOfxImageEffectPropSupportsMultiResolution, 0, 0);

    gPropSuite->propSetString(props, kOfxImageEffectPropCPURenderSupported, 0, "true");
    gPropSuite->propSetInt(props, kOfxImageEffectPropCPURenderSupported, 0, 1);

    gPropSuite->propSetString(props, kOfxImageEffectPropMetalRenderSupported, 0, "true");
    gPropSuite->propSetInt(props, kOfxImageEffectPropMetalRenderSupported, 0, 1);

    gPropSuite->propSetString(props, kOfxImageEffectPropCudaRenderSupported, 0, "false");
    gPropSuite->propSetInt(props, kOfxImageEffectPropCudaRenderSupported, 0, 0);

    gPropSuite->propSetString(props, kOfxImageEffectPropOpenCLRenderSupported, 0, "false");
    gPropSuite->propSetInt(props, kOfxImageEffectPropOpenCLRenderSupported, 0, 0);

    return kOfxStatOK;
}

static OfxStatus actionDescribeInContext(OfxImageEffectHandle effect, OfxPropertySetHandle) {
    OfxPropertySetHandle effectProps = nullptr;
    gEffectSuite->getPropertySet(effect, &effectProps);
    if (effectProps) {
        gPropSuite->propSetString(effectProps, kOfxImageEffectPropMetalEnabled, 0, "true");
        gPropSuite->propSetInt(effectProps, kOfxImageEffectPropMetalEnabled, 0, 1);
        gPropSuite->propSetString(effectProps, kOfxImageEffectPropOpenCLEnabled, 0, "false");
        gPropSuite->propSetInt(effectProps, kOfxImageEffectPropOpenCLEnabled, 0, 0);
        gPropSuite->propSetString(effectProps, kOfxImageEffectPropCudaEnabled, 0, "false");
        gPropSuite->propSetInt(effectProps, kOfxImageEffectPropCudaEnabled, 0, 0);
    }

    OfxPropertySetHandle srcProps;
    gEffectSuite->clipDefine(effect, "Source", &srcProps);
    gPropSuite->propSetString(srcProps, kOfxImageEffectPropSupportedComponents, 0, kOfxImageComponentRGBA);

    OfxPropertySetHandle dstProps;
    gEffectSuite->clipDefine(effect, "Output", &dstProps);
    gPropSuite->propSetString(dstProps, kOfxImageEffectPropSupportedComponents, 0, kOfxImageComponentRGBA);

    OfxParamSetHandle paramSet;
    gEffectSuite->getParamSet(effect, &paramSet);

    const char *colorSpaceModes[] = {"Scene Linear",
                                     "DaVinci Intermediate",
                                     "sRGB",
                                     "Rec.709 Camera OETF",
                                     "Gamma 2.2",
                                     "Gamma 2.4",
                                     "Gamma 2.6",
                                     "ARRI LogC3 (EI 800)",
                                     "ARRI LogC4",
                                     "Blackmagic Film Gen 5",
                                     "RED Log3G10",
                                     "Sony S-Log3",
                                     "Canon Log 2",
                                     "Canon Log 3",
                                     "Panasonic V-Log",
                                     "ACEScc",
                                     "ACEScct",
                                     "Apple Log",
                                     "Cineon / REDLogFilm",
                                     "Rec.2100 HLG",
                                     "ST 2084 PQ"};

    defineBoolParam(paramSet, "automatic", tr("Auto correction", "自动校正"), 1, nullptr);
    defineBoolParam(paramSet, "lens", tr("Distortion", "畸变"), 1, nullptr);
    defineBoolParam(paramSet, "vignette", tr("Vignetting", "暗角"), 1, nullptr);
    definePercentParam(paramSet, "vignetteAmount", tr("Vignetting amount (%)", "暗角强度（%）"), 100);
    definePushButtonParam(paramSet, "info", tr("Show detected lens", "查看识别结果"), nullptr);
    defineChoiceParam(paramSet, "gamma", tr("Input gamma", "输入伽马"), 1, colorSpaceModes,
                      int(std::size(colorSpaceModes)), nullptr);
    return kOfxStatOK;
}
static OfxStatus actionCreateInstance(OfxImageEffectHandle effect) {
    OfxPropertySetHandle effectProps;
    gEffectSuite->getPropertySet(effect, &effectProps);

    OfxParamSetHandle paramSet;
    gEffectSuite->getParamSet(effect, &paramSet);

    auto *data = new LensCorrectorInstanceData{};

    gEffectSuite->clipGetHandle(effect, "Source", &data->sourceClip, nullptr);
    gEffectSuite->clipGetHandle(effect, "Output", &data->outputClip, nullptr);

    gParamSuite->paramGetHandle(paramSet, "automatic", &data->master, nullptr);
    gParamSuite->paramGetHandle(paramSet, "lens", &data->lens, nullptr);
    gParamSuite->paramGetHandle(paramSet, "vignette", &data->vignette, nullptr);
    gParamSuite->paramGetHandle(paramSet, "vignetteAmount", &data->vignetteAmount, nullptr);
    gParamSuite->paramGetHandle(paramSet, "gamma", &data->gamma, nullptr);
    gPropSuite->propSetPointer(effectProps, kOfxPropInstanceData, 0, data);
    return kOfxStatOK;
}
static OfxStatus actionDestroyInstance(OfxImageEffectHandle effect) {
    auto *data = getInstanceData(effect);
    delete data;
    return kOfxStatOK;
}

static OfxStatus actionGetRoI(OfxImageEffectHandle effect, OfxPropertySetHandle inArgs,
                              OfxPropertySetHandle outArgs) {
    auto *data = getInstanceData(effect);

    OfxTime time;
    gPropSuite->propGetDouble(inArgs, kOfxPropTime, 0, &time);

    OfxRectD srcRoD;
    gEffectSuite->clipGetRegionOfDefinition(data->sourceClip, time, &srcRoD);

    srcRoD.x1 -= 2.0;
    srcRoD.y1 -= 2.0;
    srcRoD.x2 += 2.0;
    srcRoD.y2 += 2.0;

    gPropSuite->propSetDoubleN(outArgs, "OfxImageClipPropRoI_Source", 4, &srcRoD.x1);

    return kOfxStatOK;
}

static std::string sourcePath(OfxImageEffectHandle effect) {
    OfxPropertySetHandle props = nullptr;
    const char *path = nullptr;
    gEffectSuite->getPropertySet(effect, &props);
    gPropSuite->propGetString(props, kOfxImageEffectPropSrcFilePath, 0, &path);
    return path ? path : "";
}
static OfxStatus actionInstanceChanged(OfxImageEffectHandle effect, OfxPropertySetHandle args) {
    const char *name = nullptr;
    gPropSuite->propGetString(args, kOfxPropName, 0, &name);
    if (!name || strcmp(name, "info") != 0)
        return kOfxStatReplyDefault;
    auto *data = getInstanceData(effect);
    if (!data)
        return kOfxStatReplyDefault;
    auto path = sourcePath(effect);
    auto m = data->cache.get(path, true);
    if (gMessageSuite)
        gMessageSuite->message(
            effect, kOfxMessageMessage, nullptr, "%s",
            path.empty() ? tr("Bypassed: Resolve supplied no source path", "Resolve 未提供原片路径，已旁路")
                         : m.label.c_str());
    return kOfxStatOK;
}
static RenderParams settings(OfxImageEffectHandle effect, LensCorrectorInstanceData &data, int w, int h) {
    int master = 1, lens = 1, vig = 1, gamma = 1;
    gParamSuite->paramGetValue(data.master, &master);
    gParamSuite->paramGetValue(data.lens, &lens);
    gParamSuite->paramGetValue(data.vignette, &vig);
    gParamSuite->paramGetValue(data.gamma, &gamma);
    double amount = 100;
    gParamSuite->paramGetValue(data.vignetteAmount, &amount);
    RenderParams p;
    if (master && (lens || vig))
        p = data.cache.get(sourcePath(effect)).params;
    p.width = w;
    p.height = h;
    p.inputTransfer = gamma;
    p.enableLens &= lens;
    p.enableVignette &= vig && amount > 0;
    p.vignetteStrength = float(std::clamp(amount, 0., 100.) / 100.);
    p.edgeMode = 1;
    p.reconstruction = p.enableLens ? 2 : 0;
    if (p.distortionModel == 4) {
        p.coordinateScale /= std::max(1.f, .5f * std::hypot(float(w - 1), float(h - 1)));
    } else {
        // Lensfun radii: here coordinateScale holds the crop ratio. Model 0 uses the half diagonal.
        p.vignetteNormScale = 2.f * p.coordinateScale / std::max(1.f, std::hypot(float(w - 1), float(h - 1)));
        p.coordinateScale = p.distortionModel != 0 ? std::hypot(1.5f, 1.f) * p.vignetteNormScale : 0.f;
    }
    if (p.enableLens)
        p.imageScale = correctionmath::estimateAutoScale(p, w, h);
    return p;
}
static OfxStatus actionRender(OfxImageEffectHandle effect, OfxPropertySetHandle inArgs) {
    auto *data = getInstanceData(effect);

    OfxTime time;
    gPropSuite->propGetDouble(inArgs, kOfxPropTime, 0, &time);

    OfxRectI renderWindow;
    gPropSuite->propGetIntN(inArgs, kOfxImageEffectPropRenderWindow, 4, &renderWindow.x1);

    OfxPropertySetHandle srcImgProps = nullptr;
    OfxPropertySetHandle dstImgProps = nullptr;

    OfxStatus srcStat = gEffectSuite->clipGetImage(data->sourceClip, time, nullptr, &srcImgProps);
    OfxStatus dstStat = gEffectSuite->clipGetImage(data->outputClip, time, nullptr, &dstImgProps);

    if (srcStat != kOfxStatOK || dstStat != kOfxStatOK) {
        if (srcImgProps)
            gEffectSuite->clipReleaseImage(srcImgProps);
        if (dstImgProps)
            gEffectSuite->clipReleaseImage(dstImgProps);
        return kOfxStatFailed;
    }

    void *srcData = nullptr;
    void *dstData = nullptr;
    gPropSuite->propGetPointer(srcImgProps, kOfxImagePropData, 0, &srcData);
    gPropSuite->propGetPointer(dstImgProps, kOfxImagePropData, 0, &dstData);

    OfxRectI srcBounds, dstBounds;
    gPropSuite->propGetIntN(srcImgProps, kOfxImagePropBounds, 4, &srcBounds.x1);
    gPropSuite->propGetIntN(dstImgProps, kOfxImagePropBounds, 4, &dstBounds.x1);

    int srcRowBytes = 0, dstRowBytes = 0;
    gPropSuite->propGetInt(srcImgProps, kOfxImagePropRowBytes, 0, &srcRowBytes);
    gPropSuite->propGetInt(dstImgProps, kOfxImagePropRowBytes, 0, &dstRowBytes);

    int width = dstBounds.x2 - dstBounds.x1;
    int height = dstBounds.y2 - dstBounds.y1;

    const char *componentsProp = nullptr;
    gPropSuite->propGetString(dstImgProps, kOfxImageEffectPropComponents, 0, &componentsProp);
    int nComps = 4;
    if (componentsProp && strcmp(componentsProp, kOfxImageComponentRGB) == 0) {
        nComps = 3;
    }

    RenderParams params = settings(effect, *data, width, height);
    params.srcStrideFloats = srcRowBytes / sizeof(float);
    params.dstStrideFloats = dstRowBytes / sizeof(float);
    const float *gainMap = nullptr;
    size_t gainMapCount = 0;
    renderWindow.x1 -= dstBounds.x1;
    renderWindow.x2 -= dstBounds.x1;
    renderWindow.y1 -= dstBounds.y1;
    renderWindow.y2 -= dstBounds.y1;
    int metalEnabled = 0;
    gPropSuite->propGetInt(inArgs, kOfxImageEffectPropMetalEnabled, 0, &metalEnabled);

    void *cmdQueue = nullptr;
    gPropSuite->propGetPointer(inArgs, kOfxImageEffectPropMetalCommandQueue, 0, &cmdQueue);

    if (cmdQueue != nullptr) {
        RunMetalKernel(cmdQueue, srcData, dstData, &params, gainMap, gainMapCount);
    } else {
        renderCPU((const float *)srcData, (float *)dstData, width, height, nComps, renderWindow, params,
                  gainMap);
    }

    gEffectSuite->clipReleaseImage(srcImgProps);
    gEffectSuite->clipReleaseImage(dstImgProps);

    return kOfxStatOK;
}

static OfxStatus pluginMain(const char *action, const void *handle, OfxPropertySetHandle inArgs,
                            OfxPropertySetHandle outArgs) {
    try {
        OfxImageEffectHandle effect = (OfxImageEffectHandle)handle;

        if (strcmp(action, kOfxActionLoad) == 0)
            return actionLoad();

        if (strcmp(action, kOfxActionUnload) == 0)
            return actionUnload();

        if (strcmp(action, kOfxActionDescribe) == 0)
            return actionDescribe(effect);

        if (strcmp(action, kOfxImageEffectActionDescribeInContext) == 0)
            return actionDescribeInContext(effect, inArgs);

        if (strcmp(action, kOfxActionCreateInstance) == 0)
            return actionCreateInstance(effect);

        if (strcmp(action, kOfxActionDestroyInstance) == 0)
            return actionDestroyInstance(effect);

        if (strcmp(action, kOfxActionInstanceChanged) == 0)
            return actionInstanceChanged(effect, inArgs);

        if (strcmp(action, kOfxImageEffectActionRender) == 0)
            return actionRender(effect, inArgs);

        if (strcmp(action, kOfxImageEffectActionGetRegionsOfInterest) == 0)
            return actionGetRoI(effect, inArgs, outArgs);

        return kOfxStatReplyDefault;
    } catch (const std::exception &exception) {
        std::fprintf(stderr, "[AutoLens] Unhandled OFX exception: %s\n", exception.what());
        return kOfxStatFailed;
    } catch (...) {
        std::fprintf(stderr, "[AutoLens] Unhandled non-standard OFX exception.\n");
        return kOfxStatFailed;
    }
}

static OfxPlugin gPlugin = {kOfxImageEffectPluginApi, 1,       kPluginIdentifier, kPluginVersionMajor,
                            kPluginVersionMinor,      nullptr, pluginMain};

static void setHostFunc(OfxHost *host) {
    gHost = host;

    if (host) {
        gEffectSuite = (OfxImageEffectSuiteV1 *)host->fetchSuite(host->host, kOfxImageEffectSuite, 1);
        gPropSuite = (OfxPropertySuiteV1 *)host->fetchSuite(host->host, kOfxPropertySuite, 1);
        gParamSuite = (OfxParameterSuiteV1 *)host->fetchSuite(host->host, kOfxParameterSuite, 1);
        gMemorySuite = (OfxMemorySuiteV1 *)host->fetchSuite(host->host, kOfxMemorySuite, 1);
        gThreadSuite = (OfxMultiThreadSuiteV1 *)host->fetchSuite(host->host, kOfxMultiThreadSuite, 1);
        gMessageSuite = (OfxMessageSuiteV1 *)host->fetchSuite(host->host, kOfxMessageSuite, 1);
    }
}

extern "C" {

OfxStatus OfxSetHost(const OfxHost *host) {
    setHostFunc(const_cast<OfxHost *>(host));
    return kOfxStatOK;
}

int OfxGetNumberOfPlugins(void) { return 1; }

OfxPlugin *OfxGetPlugin(int nth) {
    if (nth == 0) {
        gPlugin.setHost = setHostFunc;
        return &gPlugin;
    }
    return nullptr;
}
}
