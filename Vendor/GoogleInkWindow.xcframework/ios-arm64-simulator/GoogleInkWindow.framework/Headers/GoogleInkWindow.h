#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct { double t,x,y; } NGWindowPoint;
typedef struct NGInkWindow NGInkWindow;
NGInkWindow *ng_window_create(double window_ms);
void ng_window_destroy(NGInkWindow *window);
// Pointer valid until next update or destruction. No predicted inputs.
int ng_window_extend(NGInkWindow *window, const NGWindowPoint *batch, int count, int finished,
                        const NGWindowPoint **path, int *size);
#ifdef __cplusplus
}
#endif
