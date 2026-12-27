#pragma once
#include "Database.h"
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
    std::string label = tr("Bypassed: unreadable or unsupported RAW", "未识别原片，已旁路");
};
static Match readPhoto(const std::string &path) {
    @autoreleasepool {
        NSString *s = [NSString stringWithUTF8String:path.c_str()];
        NSURL *url = [s hasPrefix:@"file:"] ? [NSURL URLWithString:s]
                                            : ([s isAbsolutePath] ? [NSURL fileURLWithPath:s] : nil);
        if (!url.isFileURL || ![@[ @"arw", @"nef", @"dng" ] containsObject:url.pathExtension.lowercaseString])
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
        bool ff = eq >= mm * .92 && eq <= mm * 1.08;
        Match m;
        bool embedded = false;
        if ([url.pathExtension.lowercaseString isEqual:@"arw"]) {
            std::ifstream file(url.fileSystemRepresentation, std::ios::binary);
            RenderParams candidate;
            embedded = sony::embedded(file, candidate);
            if (embedded)
                m.params = candidate;
        }
        if (!embedded) {
            NSString *mount = [model hasPrefix:@"ILCE-"]
                                  ? @"Sony E"
                                  : ([model.uppercaseString hasPrefix:@"NIKON Z"] ? @"Nikon Z" : nil);
            if (!mount || (!aps && !ff) ||
                !profiles::lookup(profiles::database(), lens, mount, mm, f, aps, m.params)) {
                m.label = std::string(tr("Bypassed: no match · ", "无匹配标定，已旁路 · ")) + lens.UTF8String;
                return m;
            }
        }
        char info[160];
        snprintf(info, sizeof info, " · %g mm · f/%g · %s · %s%s", mm, f,
                 aps ? "APS-C" : (ff ? tr("Full frame", "全画幅") : "?"),
                 embedded ? tr("Embedded", "机内数据") : "Lensfun",
                 m.params.enableVignette ? "" : tr(" (distortion only)", "（仅畸变）"));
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
