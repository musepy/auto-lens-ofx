#pragma once
#include "Database.h"
#include "RadialFit.h"
#import <Foundation/Foundation.h>

namespace lcp {
// Searched in order. Lightroom Classic stays first so existing matches do not change.
inline NSArray *roots() {
    return @[
        (@"/Applications/Adobe Lightroom Classic/Adobe Lightroom "
         @"Classic.app/Contents/Resources/LensProfiles/1.0"),
        @"/Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0",
        [NSHomeDirectory()
            stringByAppendingPathComponent:@"Library/Application Support/Adobe/CameraRaw/LensProfiles/1.0"]
    ];
}
inline NSXMLElement *child(NSXMLElement *n, NSString *tag) { return [n elementsForName:tag].firstObject; }
inline NSXMLElement *unwrap(NSXMLElement *n) { return child(n, @"rdf:Description") ?: n; }
inline NSString *field(NSXMLElement *n, NSString *key) {
    NSString *name = [@"stCamera:" stringByAppendingString:key];
    return [n attributeForName:name].stringValue ?: child(n, name).stringValue;
}
inline NSArray *rows(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!data.length || data.length > 32 * 1024 * 1024)
        return nil;
    NSXMLDocument *doc = [[NSXMLDocument alloc] initWithData:data
                                                     options:NSXMLNodeLoadExternalEntitiesNever
                                                       error:nil];
    return [doc nodesForXPath:@"//*[local-name()='CameraProfiles']/*[local-name()='Seq']/*[local-name()='li']"
                        error:nil];
}
inline NSString *normalize(NSString *s) { return profiles::key(s); }
inline NSString *makeKey(NSString *s) {
    return [normalize(s) stringByReplacingOccurrencesOfString:@"corporation" withString:@""];
}
inline NSArray *names(NSXMLElement *r) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *key in @[ @"Lens", @"LensPrettyName" ]) {
        NSString *name = field(r, key);
        if (name.length)
            [a addObject:name];
    }
    for (NSXMLNode *n in
         [child(child(r, @"stCamera:AlternateLensNames"), @"rdf:Seq") elementsForName:@"rdf:li"])
        if (n.stringValue.length)
            [a addObject:n.stringValue];
    return a;
}
inline NSString *matchKey(NSString *make, NSString *lens, bool raw) {
    return [NSString stringWithFormat:@"%@|%@|%d", makeKey(make), normalize(lens), raw];
}
// Inspect only the first sample when indexing. Parse the entire XML on demand.
inline NSXMLElement *header(NSString *path) {
    NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
    NSData *data = [f readDataUpToLength:16384 error:nil];
    [f closeAndReturnError:nil];
    if (!data.length)
        return nil;
    NSString *prefix = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    NSRange end = [prefix rangeOfString:@"<stCamera:PerspectiveModel"];
    if (end.location == NSNotFound)
        end = [prefix rangeOfString:@"<stCamera:FisheyeModel"];
    if (end.location == NSNotFound)
        return unwrap(rows(path).firstObject);
    NSString *text = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, end.location)]
                                           encoding:NSUTF8StringEncoding];
    if (!text)
        return nil;
    NSRange start = [text rangeOfString:@"<rdf:li"];
    if (start.location == NSNotFound)
        return unwrap(rows(path).firstObject);
    NSString *item = [text substringFromIndex:start.location];
    NSString *close = [item containsString:@"<rdf:Description"] ? @"</rdf:Description>" : @"";
    NSString *xml =
        [NSString stringWithFormat:@"<x xmlns:rdf='urn:rdf' xmlns:stCamera='urn:camera'>%@%@</rdf:li></x>",
                                   item, close];
    NSXMLElement *x = [[NSXMLElement alloc] initWithXMLString:xml error:nil];
    return unwrap(child(x, @"rdf:li")) ?: unwrap(rows(path).firstObject);
}
// Skips file names already indexed from an earlier folder.
inline NSDictionary *indexAt(NSString *folder, NSMutableSet *seen) {
    NSMutableDictionary *index = [NSMutableDictionary dictionary];
    NSMutableSet *indexed = [NSMutableSet set];
    for (NSString *file in [NSFileManager.defaultManager enumeratorAtPath:folder])
        @autoreleasepool {
            if (![file.pathExtension.lowercaseString isEqual:@"lcp"] ||
                [seen containsObject:file.lastPathComponent])
                continue;
            [indexed addObject:file.lastPathComponent];
            NSString *path = [folder stringByAppendingPathComponent:file];
            NSXMLElement *r = header(path);
            NSString *make = field(r, @"Make");
            if (!make.length)
                continue;
            for (NSString *name in names(r)) {
                NSString *k = matchKey(make, name, field(r, @"CameraRawProfile").boolValue);
                if (!index[k])
                    index[k] = [NSMutableSet set];
                [index[k] addObject:path];
            }
        }
    [seen unionSet:indexed];
    return index;
}
// One index per folder: merging them could make a unique match ambiguous.
inline NSArray *indexAll(NSArray *folders) {
    NSMutableArray *indexes = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *folder in folders)
        [indexes addObject:indexAt(folder, seen)];
    return indexes;
}
inline double transmission(const std::map<double, double> &knots, double r) {
    auto hi = knots.lower_bound(r);
    if (hi == knots.end())
        return knots.rbegin()->second;
    if (hi == knots.begin())
        return hi->second;
    auto lo = std::prev(hi);
    return lo->second + (hi->second - lo->second) * (r - lo->first) / (hi->first - lo->first);
}
using Gain = std::array<double, 5>;
template <class T> inline T blend(const std::map<double, T> &knots, double x) {
    auto hi = knots.lower_bound(x);
    if (hi == knots.end())
        return knots.rbegin()->second;
    if (hi == knots.begin())
        return hi->second;
    auto lo = std::prev(hi);
    T out = lo->second;
    for (size_t i = 0; i < out.size(); i++)
        out[i] += (hi->second[i] - out[i]) * (x - lo->first) / (hi->first - lo->first);
    return out;
}
inline bool evaluate(NSArray *records, double mm, double aperture, double crop, RenderParams &p) {
    profiles::Curve geom;
    std::map<double, double> distance;
    std::map<double, std::map<double, Gain>> gains;
    std::map<std::pair<double, double>, double> focus;
    bool fisheye = false;
    for (NSXMLElement *node in records)
        @autoreleasepool {
            NSXMLElement *row = unwrap(node);
            double f = field(row, @"FocalLength").doubleValue;
            // Fixed-lens and vintage profiles often have only normalized focal length.
            if (f <= 0)
                f = mm;
            if (f <= 0)
                continue;
            NSXMLElement *model = child(row, @"stCamera:PerspectiveModel");
            if (!model) {
                model = child(row, @"stCamera:FisheyeModel");
                if (!model)
                    continue;
                fisheye = true;
            }
            model = unwrap(model);
            double d = field(row, @"FocusDistance").doubleValue;
            double factor = field(row, @"SensorFormatFactor").doubleValue;
            if (factor <= 0)
                factor = 1;
            if (crop <= 0)
                crop = factor;
            double fx = field(model, @"FocalLengthX").doubleValue;
            if (!field(row, @"SensorFormatFactor"))
                factor = crop;
            double scale =
                fx > 0 ? std::hypot(.5, 1. / 3) * factor / (crop * fx) : std::hypot(18., 12.) / (crop * f);
            if (field(model, @"RadialDistortParam1") && (!geom.count(f) || distance[f] < d)) {
                profiles::Triple coeff{};
                for (int i = 0; i < 3; i++)
                    coeff[i] =
                        field(model, [NSString stringWithFormat:@"RadialDistortParam%d", i + 1]).doubleValue *
                        std::pow(fisheye ? 1 : scale * f, 2 * i + 2);
                geom[f] = coeff;
                distance[f] = d;
            }
            NSXMLElement *v = unwrap(child(model, @"stCamera:VignetteModel"));
            if (!v)
                continue;
            double av = field(row, @"ApertureValue").doubleValue;
            auto key = std::make_pair(f, av);
            if (focus.count(key) && focus[key] >= d)
                continue;
            auto seq = child(child(v, @"stCamera:VignetteModelPiecewiseParam"), @"rdf:Seq");
            std::map<double, double> points{{0, 1}};
            for (NSXMLNode *pt in [seq elementsForName:@"rdf:li"]) {
                NSArray *xy = [pt.stringValue componentsSeparatedByString:@","];
                if (xy.count == 2)
                    points [[xy[0] doubleValue]] = [xy[1] doubleValue];
            }
            double a = field(v, @"VignetteModelParam1").doubleValue,
                   b = field(v, @"VignetteModelParam2").doubleValue,
                   c = field(v, @"VignetteModelParam3").doubleValue;
            bool valid = true;
            Gain g = fitRadial<5>(128, [&](int i) {
                double r = i / 128., t = r * r * scale * scale;
                double light =
                    points.size() > 1 ? transmission(points, r * scale) : 1 + t * (a + t * (b + t * c));
                if (!(light > .1 && light < 1.5))
                    valid = false;
                return std::pair<double, double>{r * r, 1 / std::max(.1, light) - 1};
            });
            if (valid) {
                gains[f][av] = g;
                focus[key] = d;
            }
        }
    if (!geom.empty()) {
        double f = std::clamp(mm, geom.begin()->first, geom.rbegin()->first);
        auto k = blend(geom, f);
        double x = fisheye ? 1 : 1 / (f * f);
        p.kr2 = k[0] * x;
        p.kr1 = k[1] * x * x;
        p.kr0 = k[2] * x * x * x;
        p.enableLens = 1;
        if (fisheye) {
            p.distortionModel = 4;
            p.coordinateScale = std::hypot(18., 12.) / (mm * crop);
        }
    }
    if (!gains.empty()) {
        std::map<double, Gain> curves;
        for (auto &pair : gains)
            curves[pair.first] = blend(pair.second, 2 * std::log2(aperture));
        auto g = blend(curves, mm);
        p.k0 = g[0];
        p.k1 = g[1];
        p.k2 = g[2];
        p.k3 = g[3];
        p.k4 = g[4];
        p.enableVignette = 1;
    }
    for (int i = 0; i <= 100; i++) {
        double t = i * .01;
        double s = 1 + t * (3 * p.kr2 + t * (5 * p.kr1 + t * 7 * p.kr0));
        double g = 1 + t * (p.k0 + t * (p.k1 + t * (p.k2 + t * (p.k3 + t * p.k4))));
        if (!fisheye && !(s > .05 && s < 4))
            p.enableLens = 0;
        if (!(g > .5 && g < 10))
            p.enableVignette = 0;
    }
    return p.enableLens || p.enableVignette;
}
// Choose a newer revision only if every candidate names the same optical design.
// A generic EXIF name shared by two manufacturers cannot establish that.
inline NSString *selectProfile(NSSet *paths, NSString *camera) {
    if (paths.count <= 1)
        return paths.anyObject;
    NSMutableArray *candidates = [NSMutableArray array];
    NSMutableSet *designs = [NSMutableSet set];
    for (NSString *path in paths) {
        if ([path.lastPathComponent containsString:@" - LRM)"])
            continue;
        NSXMLElement *h = header(path);
        NSString *name = field(h, @"LensPrettyName");
        if (!name.length)
            return nil;
        NSString *design =
            [normalize(name) stringByReplacingOccurrencesOfString:@"v[0-9]+$"
                                                       withString:@""
                                                          options:NSRegularExpressionSearch
                                                            range:NSMakeRange(0, normalize(name).length)];
        [designs addObject:design];
        [candidates addObject:path];
    }
    if (designs.count != 1)
        return nil;
    NSRegularExpression *revision =
        [NSRegularExpression regularExpressionWithPattern:@" v([0-9]+)(?=[ )\\.])"
                                                  options:NSRegularExpressionCaseInsensitive
                                                    error:nil];
    NSInteger best = -1;
    NSString *winner = nil;
    for (NSString *path in candidates) {
        NSString *file = path.lastPathComponent;
        auto match = [revision firstMatchInString:file options:0 range:NSMakeRange(0, file.length)];
        NSInteger version = match ? [file substringWithRange:[match rangeAtIndex:1]].integerValue : 1;
        NSInteger score =
            2 * version + ([normalize(camera) isEqual:normalize(field(header(path), @"Model"))] ? 1 : 0);
        if (score > best) {
            winner = path;
            best = score;
        } else if (score == best)
            winner = nil;
    }
    return winner;
}
// Adobe files an L-mount lens under the brand of the camera it was measured on.
inline NSArray *makesToTry(NSString *make, bool lMount) {
    NSMutableOrderedSet *makes = [NSMutableOrderedSet orderedSetWithObject:makeKey(make)];
    if (lMount)
        [makes addObjectsFromArray:@[ @"sigma", @"panasonic", @"leicacameraag" ]];
    return makes.array;
}
// The first folder and brand that know the lens decide. Ambiguity there is not resolved elsewhere.
inline NSString *find(NSArray *indexes, NSString *make, NSString *camera, NSString *lens, bool raw,
                      bool lMount) {
    for (NSDictionary *index in indexes)
        for (NSString *brand in makesToTry(make, lMount)) {
            NSSet *paths = index[matchKey(brand, lens, raw)];
            if (paths.count)
                return selectProfile(paths, camera);
        }
    return nil;
}
inline bool lookup(NSString *make, NSString *camera, NSString *lens, bool raw, bool lMount, double mm,
                   double aperture, double crop, RenderParams &p) {
    static NSArray *indexes = indexAll(roots());
    NSString *path = find(indexes, make, camera, lens, raw, lMount);
    if (!path)
        return false;
    RenderParams candidate;
    if (!evaluate(rows(path), mm, aperture, crop, candidate))
        return false;
    p = candidate;
    return true;
}
} // namespace lcp
