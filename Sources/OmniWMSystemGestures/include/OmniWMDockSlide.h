// SPDX-License-Identifier: GPL-2.0-only
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <CoreGraphics/CoreGraphics.h>

typedef struct {
    uint32_t window;
    float baseWidth, baseHeight;
    CGPoint target;
    bool resetFirst, apply;
} OmniWMDockSlideMove;

// Absolute presentation in WindowServer points. A scale of 1 at the original
// origin restores a window that started with an unmodified transform.
typedef struct {
    uint32_t window;
    float x, y, scale;
} OmniWMDockTransform;

enum { OmniWMDockBatchWindowLimit = 255 };

// Probe once before starting a session. Acceptance only confirms dispatch.
// Verify geometry before handing control back, including after a lost reply.
bool omniwm_dock_batch_available(void);
bool omniwm_dock_batch_submit(const OmniWMDockTransform *_Nonnull transforms, size_t count);
// Writes one frame in submission order without waiting for Dock on the display thread.
bool omniwm_dock_batch_enqueue(const OmniWMDockTransform *_Nonnull transforms, size_t count);

typedef struct {
    uint32_t window;
    CGPoint target;
    bool accepted;
} OmniWMPhysicalSlideMove;

void omniwm_dock_slide_move_windows(OmniWMPhysicalSlideMove *_Nonnull moves, size_t count);
// For animation ticks. Accepted means submitted to Dock. Verify placement using
// WindowServer geometry on subsequent ticks. Restoration uses move_windows.
void omniwm_dock_slide_enqueue_windows(OmniWMPhysicalSlideMove *_Nonnull moves, size_t count);
// Submits inline and shares reply slots with enqueue_windows. True means the
// request was written, not that Dock acknowledged or applied the order.
bool omniwm_dock_slide_enqueue_window_order(uint32_t window, bool visible);
bool omniwm_dock_slide_available(void);
bool omniwm_dock_order_parked_window(uint32_t window, bool visible);
bool omniwm_dock_show_parked_preview(uint32_t window);
bool omniwm_dock_slide_move_window(uint32_t window, CGPoint target);
bool omniwm_dock_scroll_window(uint32_t window, CGRect target);
bool omniwm_dock_slide_transform(uint32_t window, CGAffineTransform *_Nonnull transform);
bool omniwm_dock_slide_geometry(uint32_t window, CGRect *_Nonnull base, CGAffineTransform *_Nonnull transform);
bool omniwm_dock_slide_geometry_on_connection(int connection, uint32_t window, CGRect *_Nonnull base,
                                              CGAffineTransform *_Nonnull transform);
bool omniwm_dock_slide_at_position(CGAffineTransform transform, CGPoint position);
bool omniwm_dock_slide_submit(const OmniWMDockSlideMove *_Nonnull moves, size_t count);
bool omniwm_dock_slide_restore_translation(uint32_t window);
