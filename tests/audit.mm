#include "LCP.h"
#include <cstdio>
int main(int argc, char **argv) {
    @autoreleasepool {
        NSString *root = argc > 1 ? @(argv[1]) : lcp::roots().firstObject;
        auto index = lcp::indexAt(root, [NSMutableSet set]);
        int unique = 0;
        int total = 0, read = 0, indexed = 0, both = 0, dist = 0, vig = 0, noMatch = 0;
        for (NSString *file in [NSFileManager.defaultManager enumeratorAtPath:root])
            @autoreleasepool {
                if (![file.pathExtension.lowercaseString isEqual:@"lcp"])
                    continue;
                total++;
                auto path = [root stringByAppendingPathComponent:file];
                auto records = lcp::rows(path);
                if (!records.count)
                    continue;
                read++;
                auto row = lcp::unwrap(records.firstObject);
                auto h = lcp::header(path);
                if (lcp::names(h).count && lcp::field(h, @"Make").length)
                    indexed++;
                if (![lcp::names(h) isEqual:lcp::names(row)])
                    noMatch++;
                for (NSString *name in lcp::names(h)) {
                    NSString *key = lcp::matchKey(lcp::field(h, @"Make"), name,
                                                  lcp::field(h, @"CameraRawProfile").boolValue);
                    if ([index[key] count] == 1) {
                        unique++;
                        break;
                    }
                }
                double f = lcp::field(row, @"FocalLength").doubleValue;
                double crop = lcp::field(row, @"SensorFormatFactor").doubleValue;
                if (f <= 0) {
                    auto model = lcp::unwrap(lcp::child(row, @"stCamera:PerspectiveModel")
                                                 ?: lcp::child(row, @"stCamera:FisheyeModel"));
                    f = 36 * lcp::field(model, @"FocalLengthX").doubleValue / std::max(crop, 1.);
                }
                RenderParams p;
                if (f > 0 && lcp::evaluate(records, f, 4, crop > 0 ? crop : 1, p)) {
                    if (p.enableLens && p.enableVignette)
                        both++;
                    else if (p.enableLens)
                        dist++;
                    else
                        vig++;
                }
            }
        printf("profiles with at least one unique alias=%d\n", unique);
        printf("total=%d read=%d named=%d mismatched_headers=%d both=%d geometry_only=%d shading_only=%d "
               "bypass=%d\n",
               total, read, indexed, noMatch, both, dist, vig, total - both - dist - vig);
        return total > 0 && read == total && noMatch == 0 ? 0 : 1;
    }
}
