// SPDX-License-Identifier: GPL-2.0-only
#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint32_t width;
    uint32_t height;
} OmniWMDesktopScaleSize;

OmniWMDesktopScaleSize OmniWMDesktopScalePoints(int scale);
// Returns the supported physical display, or zero.
uint32_t OmniWMDesktopScaleDisplay(void);
int OmniWMRunDesktopScaleSession(const char *executable, int scale);
int OmniWMRunDesktopScaleSource(void);
bool OmniWMIsDesktopScaleSource(uint32_t display);
