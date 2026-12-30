#pragma once
#include "LCP.h"
#include "Panasonic.h"
#include "Sony.h"
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <mutex>
#include <vector>

inline const char *tr(const char *english, const char *chinese) {
    static bool zh = [NSLocale.preferredLanguages.firstObject hasPrefix:@"zh"];
    return zh ? chinese : english;
}
struct Match {
    RenderParams params;
    std::string label = tr("Bypassed: unreadable or unsupported source", "未识别原片，已旁路");
};
static NSString *mountFor(NSString *make, NSString *model) {
    NSString *m = model.uppercaseString, *brand = make.uppercaseString;
    if ([m hasPrefix:@"ILCE-"])
        return @"Sony E";
    if ([m hasPrefix:@"NIKON Z"])
        return @"Nikon Z";
    if (([brand hasPrefix:@"PANASONIC"] && [m hasPrefix:@"DC-S"]) ||
        ([brand hasPrefix:@"LEICA"] && [m containsString:@" SL"]) ||
        ([brand hasPrefix:@"SIGMA"] && [m containsString:@"FP"]))
        return @"Leica L";
    return nil;
}
static Match readPhoto(const std::string &path) {
    @autoreleasepool {
        NSString *s = [NSString stringWithUTF8String:path.c_str()];
        NSURL *url = [s hasPrefix:@"file:"] ? [NSURL URLWithString:s]
                                            : ([s isAbsolutePath] ? [NSURL fileURLWithPath:s] : nil);
        NSString *ext = url.pathExtension.lowercaseString;
        bool raw = [@[
            @"arw", @"nef", @"nrw", @"dng", @"cr2", @"cr3", @"crw", @"orf", @"raf", @"rw2",
            @"pef", @"srw", @"3fr", @"iiq", @"rwl", @"mos", @"mrw", @"srf", @"sr2", @"fff"
        ] containsObject:ext];
        if (!url.isFileURL ||
            (!raw && ![@[ @"jpg", @"jpeg", @"tiff", @"tif", @"heic", @"heif", @"png" ] containsObject:ext]))
            return {};
        auto src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
        if (!src)
            return {};
        NSDictionary *meta = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, nullptr));
        CFRelease(src);
        NSDictionary *e = meta[@"{Exif}"];
        NSString *model = meta[@"{TIFF}"][@"Model"], *lens = e[@"LensModel"];
        if (![lens isKindOfClass:NSString.class] || ![model isKindOfClass:NSString.class])
            return {};
        double mm = [e[@"FocalLength"] doubleValue], f = [e[@"FNumber"] doubleValue];
        if (!(mm > 0 && mm < 3000 && f > 0 && f < 256))
            return {};
        double eq = [e[@"FocalLenIn35mmFilm"] doubleValue];
        bool aps = [model isEqualToString:@"ILCE-6300"] || (eq > 1.35 * mm && eq < 1.7 * mm);
        Match m;
        NSString *make = meta[@"{TIFF}"][@"Make"];
        if (![make isKindOfClass:NSString.class])
            make = nil;
        NSString *mount = mountFor(make, model);
        // L-mount bodies matched above are full frame unless the file says it was cropped.
        bool lMount = [mount isEqual:@"Leica L"];
        bool ff = (eq >= mm * .92 && eq <= mm * 1.08) || (eq <= 0 && lMount);
        double crop = ff ? 1. : (eq > 0 ? eq / mm : (aps ? 1.5 : 0));
        if (aps && [model hasPrefix:@"ILCE-"])
            crop = 1.5;
        bool local = make && lcp::lookup(make, model, lens, raw, lMount, mm, f, crop, m.params);
        bool embedded = false;
        if (!local && [ext isEqual:@"arw"]) {
            std::ifstream file(url.fileSystemRepresentation, std::ios::binary);
            RenderParams candidate;
            embedded = sony::embedded(file, candidate);
            if (embedded)
                m.params = candidate;
        }
        bool lensfun = false;
        if (!embedded && !m.params.enableLens && raw && mount && (aps || ff)) {
            RenderParams candidate;
            if (profiles::lookup(profiles::database(), lens, mount, mm, f, aps, candidate)) {
                if (!local) {
                    m.params = candidate;
                } else {
                    // Some LCPs only describe vignetting. Take the geometry from Lensfun and keep
                    // the LCP vignetting, whose radius does not depend on it.
                    m.params.kr0 = candidate.kr0;
                    m.params.kr1 = candidate.kr1;
                    m.params.kr2 = candidate.kr2;
                    m.params.kr3 = candidate.kr3;
                    m.params.distortionModel = candidate.distortionModel;
                    m.params.coordinateScale = candidate.coordinateScale;
                    m.params.enableLens = candidate.enableLens;
                }
                lensfun = true;
            }
        }
        bool recipe = false;
        if ([ext isEqual:@"rw2"] || [ext isEqual:@"rwl"]) {
            // The geometry the camera used for its own JPEG beats any profile.
            std::ifstream file(url.fileSystemRepresentation, std::ios::binary);
            recipe = panasonic::embedded(file, m.params);
        }
        if (!local && !embedded && !lensfun && !recipe) {
            m.label = std::string(tr("Bypassed: no match · ", "无匹配标定，已旁路 · ")) + lens.UTF8String;
            return m;
        }
        std::string source = local ? "LCP" : (lensfun ? "Lensfun" : "");
        if (embedded || recipe) {
            const bool shading = recipe && m.params.enableVignette;
            source = std::string(tr("Embedded", "机内数据")) + (shading ? " + " + source : "");
        } else if (local && lensfun) {
            source = "LCP + Lensfun";
        }
        char info[160];
        snprintf(info, sizeof info, " · %g mm · f/%g · %s · %s%s", mm, f,
                 aps ? "APS-C" : (ff ? tr("Full frame", "全画幅") : "?"),
                 source.c_str(),
                 !m.params.enableLens      ? tr(" (vignetting only)", "（仅暗角）")
                 : m.params.enableVignette ? ""
                                           : tr(" (distortion only)", "（仅畸变）"));
        m.label = std::string(lens.UTF8String) + info;
        return m;
    }
}
struct PhotoCache {
    std::mutex mutex;
    std::string last;
    Match match;
    Match get(std::string path, bool refresh = false) {
        std::lock_guard<std::mutex> lock(mutex);
        if (refresh || path != last) {
            match = readPhoto(path);
            last = path;
        }
        return match;
    }
};
