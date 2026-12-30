#include "AutoLens.mm"
#import <Metal/Metal.h>
#include <cassert>
#include <fstream>
#include <sstream>
int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *fixture = @"tests/fixture.lcp.xml";
        auto header = lcp::header(fixture);
        assert([lcp::names(header) containsObject:@"Alternate 25"]);
        RenderParams calibration;
        assert(lcp::evaluate(lcp::rows(fixture), 25, 4, 1, calibration));
        assert(calibration.enableLens && calibration.enableVignette);
        assert(std::abs(calibration.kr2 + .05 * 468 / 625) < 1e-6);
        assert(std::abs(correctionmath::profileVignetteGain(1, 0, 1, calibration) -
                        1 / (1 - .25 * 468 / 625)) < 1e-4);
        assert(![lcp::matchKey(@"Example", @"Example 25", true)
            isEqual:lcp::matchKey(@"Example", @"Example 25", false)]);
        auto rows = profiles::database();
        assert(rows.count > 0);
        RenderParams p;
        assert(profiles::lookup(rows, @"NIKKOR Z 35mm f/1.8 S", @"Nikon Z", 35, 4, false, p));
        assert(p.enableLens && p.enableVignette);
        assert(!profiles::lookup(rows, @"unknown", @"Sony E", 28, 4, false, p));
        assert(!profiles::lookup(rows, @"E 28-75mm F2.8 A063", @"Sony E", 80, 4, false, p));
        // The camera writes "28 - 70mm", Lensfun lists "28-70mm".
        assert(profiles::lookup(rows, @"28 - 70mm F2.8 DG DN | Contemporary 021", @"Leica L", 70, 2.8, false, p));
        assert([mountFor(@"Panasonic", @"DC-S5M2") isEqual:@"Leica L"]);
        assert(!mountFor(@"Panasonic", @"DC-GH5"));
        auto entry = [](NSString *make, NSArray *paths) {
            return @{lcp::matchKey(make, @"Shared 50", true) : [NSSet setWithArray:paths]};
        };
        auto find = [](NSArray *indexes, bool lMount) {
            return lcp::find(indexes, @"Panasonic", @"DC-S5M2", @"Shared 50", true, lMount);
        };
        NSDictionary *first = entry(@"SIGMA", @[ @"/first.lcp" ]), *second = entry(@"SIGMA", @[ @"/second.lcp" ]);
        assert([find(@[ first, second ], true) isEqual:@"/first.lcp"]);
        assert([find(@[ @{}, second ], true) isEqual:@"/second.lcp"]);
        assert(!find(@[ first ], false));
        assert(!find(@[ entry(@"Panasonic", @[ @"/a.lcp", @"/b.lcp" ]), first ], true));
        // Tag 0x0119 as written by a DC-S5M2 with the Sigma 28-70mm at 63 mm.
        const int16_t recipe[16] = {-2748, 8456, 84,  489, -461, -1330, 42,    26369,
                                    -1005, 204,  346, 142, 3606, 704,   31178, -28850};
        std::string rw2("IIU\0\x08\0\0\0\x01\0\x19\x01\x07\0\x20\0\0\0\x16\0\0\0", 22);
        rw2.append((const char *)recipe, sizeof recipe);
        std::istringstream lumix(rw2);
        RenderParams own;
        assert(panasonic::embedded(lumix, own) && own.enableLens);
        assert(std::abs(own.kr3 - .95941) < 1e-4);
        assert(std::abs(own.kr0 + own.kr1 + own.kr2 + own.kr3 - 1) < 1e-3);
        assert(std::abs(correctionmath::estimateAutoScale(own, 6000, 4000) - 1) < 1e-3);
        rw2[40] ^= 1;
        std::istringstream damaged(rw2);
        assert(!panasonic::embedded(damaged, own));
        std::istringstream invalid("II*");
        assert(!sony::embedded(invalid, p));
        sony::Samples sample{16};
        for (int i = 1; i <= 16; i++)
            sample[i] = std::lround(-1000 * std::pow((i - .5) / 15, 2));
        auto fit = sony::fit<3>(sample, false);
        assert(std::abs(fit[0] + 1000. / 16384) < .001);
        printf("Loaded %lu profiles. Matching, bypass and radial fit passed.\n", (unsigned long)rows.count);

        auto dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            puts("Metal device unavailable, skipping GPU parity.");
            return 0;
        }
        auto q = [dev newCommandQueue];
        assert(q);
        const int w = 151, h = 101, n = w * h * 4;
        std::vector<float> in(n), out(n);
        for (int i = 0; i < n; i++)
            in[i] = (i % 4 == 3) ? 1 : 0.24 + 0.001 * (i % 107);
        auto src = [dev newBufferWithBytes:in.data() length:n * 4 options:MTLResourceStorageModeShared];
        auto dst = [dev newBufferWithLength:n * 4 options:MTLResourceStorageModeShared];
        auto check = [&](Match m) {
            RenderParams p = m.params;
            p.width = w;
            p.height = h;
            p.srcStrideFloats = p.dstStrideFloats = 4 * w;
            p.inputTransfer = 1;
            p.edgeMode = 1;
            p.reconstruction = p.enableLens ? 2 : 0;
            if (p.vignetteModel == 1) {
                p.coordinateScale = 2.f / (h - 1);
                p.vignetteNormScale = 2.f / std::hypot(w - 1, h - 1);
            }
            if (p.enableLens)
                p.imageScale = correctionmath::estimateAutoScale(p, w, h);
            renderCPU(in.data(), out.data(), w, h, 4, {0, 0, w, h}, p, nullptr);
            RunMetalKernel((__bridge void *)q, (__bridge void *)src, (__bridge void *)dst, &p, nullptr, 0);
            auto barrier = [q commandBuffer];
            [barrier commit];
            [barrier waitUntilCompleted];
            float error = 0;
            for (int i = 0; i < n; i++) {
                auto y = ((float *)dst.contents)[i];
                assert(std::isfinite(y) && std::isfinite(out[i]));
                if (!p.enableLens)
                    assert(y == in[i] && out[i] == in[i]);
                error = std::max(error, std::abs(y - out[i]));
            }
            printf("%s err %g\n", m.label.c_str(), error);
            fflush(stdout);
            assert(error < .002);
        };
        PhotoCache c;
        check(c.get(""));
        check(c.get("/missing.arw"));
        Match known;
        known.label = "Lensfun test";
        assert(profiles::lookup(rows, @"E 28-75mm F2.8 A063", @"Sony E", 42, 4, false, known.params));
        known.params.vignetteNormScale = 2.f / std::hypot(w - 1, h - 1);
        known.params.coordinateScale = 2.f / (h - 1);
        check(known);
        known.label = "Half vignetting";
        known.params.vignetteStrength = .5f;
        check(known);
        for (int i = 1; i < argc; i++) {
            auto m = c.get(argv[i]);
            printf("%s\n", m.label.c_str());
            assert(m.params.enableLens && m.params.enableVignette);
            check(m);
            assert(!c.get("").params.enableLens);
        }
    }
}
