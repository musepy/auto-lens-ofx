/*
 * Defines the fixed-layout packet shared by OFX, CPU code, and Metal, plus
 * identity pruning before dispatch. Field order and sizes are an ABI: changes
 * must be mirrored in embedded MSL and the size assertion. See CorrectionMath.h for
 * indexes and processing semantics.
 */

#ifndef LENS_CORRECTOR_OFX_RENDER_PARAMS_H
#define LENS_CORRECTOR_OFX_RENDER_PARAMS_H

#include <type_traits>

struct RenderParams {
    int width = 0;
    int height = 0;
    int srcStrideFloats = 0;
    int dstStrideFloats = 0;

    float centerX = 0.5f;
    float centerY = 0.5f;
    float kr0 = 0.0f, kr1 = 0.0f, kr2 = 0.0f, kr3 = 1.0f;
    float k0 = 0.0f, k1 = 0.0f, k2 = 0.0f, k3 = 0.0f, k4 = 0.0f;

    float strength = 1.0f;
    int inputTransfer = 0;
    int edgeMode = 0;
    int reconstruction = 0;
    int enableLens = 0;
    int enableVignette = 0;
    int enableTCA = 0;
    int enableGeometry = 0;
    int tcaModel = 0;

    float tcaKr = 1.0f, tcaKb = 1.0f;
    float tcaBr = 0.0f, tcaCr = 0.0f, tcaVr = 1.0f;
    float tcaBb = 0.0f, tcaCb = 0.0f, tcaVb = 1.0f;

    int enableCreativeTCA = 0;
    int creativeTCAModel = 0;
    float creativeTCAKr = 0.0f, creativeTCAKb = 0.0f;
    float creativeTCABr = 0.0f, creativeTCACr = 0.0f, creativeTCAVr = 0.0f;
    float creativeTCABb = 0.0f, creativeTCACb = 0.0f, creativeTCAVb = 0.0f;

    int distortionModel = 0;
    int distortionDirection = 0;
    int sourceProjection = 0;
    int targetProjection = 0;
    float coordinateScale = 0.0f;
    float projectionFocal = 0.0f;
    float imageScale = 1.0f;
    int autoScale = 1;

    float tangentialP1 = 0.0f, tangentialP2 = 0.0f;

    float perspectiveYaw = 0.0f;
    float perspectivePitch = 0.0f;
    float perspectiveRoll = 0.0f;

    float tcaRedEdgeShift = 0.0f;
    float tcaBlueEdgeShift = 0.0f;

    int vignetteModel = 0;
    float vignetteNormScale = 1.0f;

    int gainMapPointsV = 0, gainMapPointsH = 0;
    int gainMapOrientation = 1;
    float gainMapSpacingV = 1.0f, gainMapSpacingH = 1.0f;
    float gainMapOriginV = 0.0f, gainMapOriginH = 0.0f;
    float gainMapActiveWidth = 0.0f, gainMapActiveHeight = 0.0f;
    float gainMapCropX = 0.0f, gainMapCropY = 0.0f;
    float gainMapCropWidth = 0.0f, gainMapCropHeight = 0.0f;

    float planeR0 = 0.0f, planeR1 = 0.0f, planeR2 = 0.0f, planeR3 = 1.0f;
    float planeB0 = 0.0f, planeB1 = 0.0f, planeB2 = 0.0f, planeB3 = 1.0f;
    float planeRP1 = 0.0f, planeRP2 = 0.0f;
    float planeBP1 = 0.0f, planeBP2 = 0.0f;

    float vignetteStrength = 1.0f; // share of the vignetting correction, in stops
};

static_assert(std::is_standard_layout<RenderParams>::value,
              "Metal parameters must remain standard-layout");
static_assert(sizeof(RenderParams) == 340,
              "Update the MSL RenderParams declaration when this layout changes");

inline void disableIdentityTransforms(RenderParams& p) {
    if (p.kr0 == 0.0f && p.kr1 == 0.0f && p.kr2 == 0.0f && p.kr3 == 1.0f &&
        p.sourceProjection == p.targetProjection &&
        p.tangentialP1 == 0.0f && p.tangentialP2 == 0.0f &&
        p.perspectiveYaw == 0.0f && p.perspectivePitch == 0.0f &&
        p.perspectiveRoll == 0.0f && p.imageScale == 1.0f)
        p.enableLens = 0;
    if (p.vignetteModel != 2 && p.k0 == 0.0f && p.k1 == 0.0f && p.k2 == 0.0f &&
        p.k3 == 0.0f && p.k4 == 0.0f)
        p.enableVignette = 0;
    const bool identityTCA = p.tcaModel == 2 ? false : p.tcaModel == 1
        ? (p.tcaBr == 0.0f && p.tcaCr == 0.0f && p.tcaVr == 1.0f &&
           p.tcaBb == 0.0f && p.tcaCb == 0.0f && p.tcaVb == 1.0f)
        : (p.tcaKr == 1.0f && p.tcaKb == 1.0f);
    if (identityTCA) p.enableTCA = 0;
    const bool identityCreative = p.creativeTCAModel == 1
        ? (p.creativeTCABr == 0.0f && p.creativeTCACr == 0.0f && p.creativeTCAVr == 0.0f &&
           p.creativeTCABb == 0.0f && p.creativeTCACb == 0.0f && p.creativeTCAVb == 0.0f)
        : (p.creativeTCAKr == 0.0f && p.creativeTCAKb == 0.0f);
    if (identityCreative) p.enableCreativeTCA = 0;
}

#endif
