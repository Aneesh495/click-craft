#ifndef CRAFT_WINDOWS_BRIDGE_H
#define CRAFT_WINDOWS_BRIDGE_H

#include <stdint.h>

enum {
    CCW_OK = 0, CCW_UNAVAILABLE = 1, CCW_FOCUS_LOST = 2, CCW_GEOMETRY = 3,
    CCW_ACCESS_DENIED = 4, CCW_REJECTED = 5, CCW_TIMEOUT = 6
};

enum { CCW_DOWN = 1, CCW_UP = 2, CCW_DRAG = 3, CCW_SCROLL = 4 };
enum { CCW_LEFT = 1, CCW_RIGHT = 2 };

typedef struct {
    uint64_t handle;
    uint32_t pid;
    uint32_t token;
    uint32_t generation;
    int32_t left;
    int32_t top;
    int32_t width;
    int32_t height;
    uint32_t dpi;
} CCWinTarget;

uint64_t ccw_now(void);
uint32_t ccw_pid(void);
void ccw_setup(void);
void ccw_sleep(uint32_t milliseconds);
int ccw_canvas(const char *path, uint32_t token, uint32_t owner, int ready);
int ccw_find(uint32_t canvas, uint32_t token, CCWinTarget *target);
int ccw_check(const CCWinTarget *target);
int ccw_ready(const CCWinTarget *target);
int ccw_enable_ready(const CCWinTarget *target);
void ccw_terminate_fixture_controller(void);
int ccw_emit(const CCWinTarget *target, uint32_t marker, int kind, int button, int value, double x, double y);
int ccw_switch_to_decoy(const CCWinTarget *target);
int ccw_finish(const CCWinTarget *target);

#endif
