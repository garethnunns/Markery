#include "MarkeryEngineCore.h"

#include <dlfcn.h>
#include <new>

// NDI's own library, which isn't open source. It's never linked to or shipped:
// it's loaded if somebody has installed it and turns NDI on. These are the few
// parts of it that are used, laid out as version 5 and later have them.
namespace {
struct SendCreate {
    const char *name;
    const char *groups;
    bool clockVideo;
    bool clockAudio;
};

struct VideoFrame {
    int width, height;
    uint32_t fourCC;
    int rateN, rateD;
    float aspect;
    int format;
    int64_t timecode;
    const uint8_t *data;
    int stride;
    const char *metadata;
    int64_t timestamp;
};

constexpr uint32_t kBGRX = 'B' | 'G' << 8 | 'R' << 16 | 'X' << 24;
constexpr int kProgressive = 1;

struct Library {
    bool (*initialize)() = nullptr;
    void *(*create)(const SendCreate *) = nullptr;
    void (*destroy)(void *) = nullptr;
    void (*send)(void *, const VideoFrame *) = nullptr;
    int (*watchers)(void *, uint32_t) = nullptr;
    bool isReady = false;

    Library() {
        // where NDI's own installers put it on a Mac
        void *library = dlopen("/usr/local/lib/libndi.dylib", RTLD_NOW | RTLD_LOCAL);
        if (!library) return;
        auto find = [&](auto &function, const char *name) {
            function = reinterpret_cast<std::remove_reference_t<decltype(function)>>(dlsym(library, name));
            return function != nullptr;
        };
        isReady = find(initialize, "NDIlib_initialize") && find(create, "NDIlib_send_create")
            && find(destroy, "NDIlib_send_destroy") && find(send, "NDIlib_send_send_video_v2")
            && find(watchers, "NDIlib_send_get_no_connections") && initialize();
    }
};

const Library &library() {
    static const Library shared;
    return shared;
}
}  // namespace

struct MKNDISender {
    void *sender;
};

bool mk_ndi_load(void) { return library().isReady; }

MKNDISender *mk_ndi_create(const char *name) {
    if (!library().isReady) return nullptr;
    const SendCreate setup = {name, nullptr, false, false};
    void *sender = library().create(&setup);
    return sender ? new (std::nothrow) MKNDISender{sender} : nullptr;
}

void mk_ndi_destroy(MKNDISender *sender) {
    library().destroy(sender->sender);
    delete sender;
}

int mk_ndi_watchers(MKNDISender *sender) { return library().watchers(sender->sender, 0); }

void mk_ndi_send(MKNDISender *sender, const uint8_t *pixels, int width, int height, int stride, int rate) {
    VideoFrame frame = {};
    frame.width = width;
    frame.height = height;
    frame.fourCC = kBGRX;
    frame.rateN = rate * 1000;
    frame.rateD = 1000;
    frame.aspect = float(width) / float(height);
    frame.format = kProgressive;
    frame.timecode = INT64_MAX;  // it works out its own
    frame.data = pixels;
    frame.stride = stride;
    library().send(sender->sender, &frame);
}
