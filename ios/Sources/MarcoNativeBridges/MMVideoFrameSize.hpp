// Copyright (C) 2026 Pilipala. SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <cmath>
#include <cstdint>

struct MMDrawableSize {
    int width;
    int height;
};

// A six-frame 4K RGBA16F pool alone would consume ~380 MiB. Backpressure
// already skips writes while Metal holds all leases, so triple-buffer UHD.
static inline int MMVideoPoolSize(int width, int height, int available) {
    return (std::int64_t)width * height >= 5000000 && available > 3 ? 3 : available;
}

static inline MMDrawableSize MMVideoFrameSize(int videoW, int videoH, bool inlineVideo = false) {
    double srcW = (videoW >= 32) ? static_cast<double>(videoW) : 1280.0;
    double srcH = (videoH >= 32) ? static_cast<double>(videoH) : 720.0;
    // Preserve UHD and DCI 4K including portrait video. Only actual PiP is small.
    const double maxW = inlineVideo ? (srcW >= srcH ? 4096.0 : 2160.0) : 854.0;
    const double maxH = inlineVideo ? (srcW >= srcH ? 2160.0 : 4096.0) : 480.0;
    double scale = std::fmin(maxW / srcW, maxH / srcH);
    if (scale > 1.0) {
        scale = 1.0;
    }
    int outW = static_cast<int>(std::lround(srcW * scale)) & ~1;
    int outH = static_cast<int>(std::lround(srcH * scale)) & ~1;
    if (outW < 160) outW = 160;
    if (outH < 90) outH = 90;
    return { outW, outH };
}
