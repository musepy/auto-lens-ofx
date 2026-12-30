#pragma once
#import <Foundation/Foundation.h>
#include "RenderParams.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <dlfcn.h>
#include <map>
#include <string>

namespace profiles {
using Triple = std::array<double, 3>;
using Curve = std::map<double, Triple>;
inline Triple interpolate(const Curve &rows, double x) {
    auto b = rows.lower_bound(x);
    if (b == rows.end())
        return rows.rbegin()->second;
    if (b == rows.begin() || b->first == x)
        return b->second;
    auto a = std::prev(b);
    auto result = a->second;
    for (int i = 0; i < 3; i++)
        result[i] += (b->second[i] - result[i]) * (x - a->first) / (b->first - a->first);
    return result;
}
// Cameras and databases disagree on spacing ("28 - 70mm" vs "28-70mm") and "f/2.8" vs "F2.8".
inline NSString *key(NSString *lens) {
    NSString *s = [[lens lowercaseString] stringByReplacingOccurrencesOfString:@"f/" withString:@"f"];
    s = [s stringByReplacingOccurrencesOfString:@"\u2013" withString:@"-"];
    return [[s componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        componentsJoinedByString:@""];
}
inline NSArray *database() {
    static NSArray *rows = []() -> NSArray * {
        Dl_info info{};
        if (!dladdr((const void *)&database, &info))
            return nil;
        NSString *contents =
            [[@(info.dli_fname) stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        NSData *data = [NSData
            dataWithContentsOfFile:[contents stringByAppendingPathComponent:@"Resources/profiles.json"]];
        return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    }();
    return rows;
}
inline bool lookup(NSArray *rows, NSString *lens, NSString *mount, double mm, double aperture, bool aps,
                   RenderParams &p) {
    NSDictionary *found = nil;
    NSString *target = key(lens);
    for (NSDictionary *r in rows) {
        if (![r[@"mount"] isEqual:mount] || (!aps && [r[@"crop"] doubleValue] > 1.1))
            continue;
        if (![target isEqual:key(r[@"exif"])] && ![target isEqual:key(r[@"name"])])
            continue;
        if (found)
            return false;
        found = r;
    }
    if (!found)
        return false;
    Curve d;
    std::map<double, Curve> vig;
    for (NSArray *row in found[@"d"]) {
        Triple k{};
        for (NSUInteger i = 1; i < row.count && i <= 3; i++)
            k[i - 1] = [row[i] doubleValue];
        d [[row[0] doubleValue]] = k;
    }
    if (d.empty() || mm < d.begin()->first - .5 || mm > d.rbegin()->first + .5)
        return false;
    auto k = interpolate(d, mm);
    p.distortionModel =
        [found[@"model"] isEqual:@"ptlens"] ? 3 : ([found[@"model"] isEqual:@"poly5"] ? 2 : 1);
    p.kr0 = k[0];
    p.kr1 = k[1];
    p.kr2 = k[2];
    p.enableLens = 1;
    // Convert calibration radii to the captured sensor diagonal.
    p.coordinateScale = [found[@"crop"] doubleValue] / (aps ? 1.534 : 1.);
    for (NSArray *row in found[@"v"])
        vig [[row[0] doubleValue]][1. / [row[1] doubleValue]] = {
            [row[2] doubleValue], [row[3] doubleValue], [row[4] doubleValue]};
    if (!vig.empty()) {
        Curve knots;
        for (const auto &item : vig)
            knots[item.first] = interpolate(item.second, 1. / aperture);
        auto g = interpolate(knots, mm);
        p.k0 = g[0];
        p.k1 = g[1];
        p.k2 = g[2];
        p.enableVignette = p.vignetteModel = 1;
        for (int i = 0; i <= 100; i++) {
            double x = i * .01 * p.coordinateScale * p.coordinateScale;
            if (1 + x * (g[0] + x * (g[1] + x * g[2])) < .10) {
                p.enableVignette = 0;
                break;
            }
        }
    }
    return true;
}
} // namespace profiles
