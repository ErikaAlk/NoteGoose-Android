#pragma once
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct { double x, y, t, pressure, altitude; } InkInput;
typedef struct { double x, y, radius; } InkKnot;
typedef enum { InkLegacy, InkMarker, InkBallpoint, InkFountain, InkWritingFountain, InkStabilizedFountain, InkAveragedFountain, InkBristle, InkGraphite, InkContactFountain, InkMeasuredFountain } InkNib;
typedef struct { double width, smoothing, velocity, corner, pressureCurve, taper; InkNib nib; } InkSettings;
int ink_marker_is_straight(const InkKnot *knots, size_t count, double width);
void ink_model(const InkInput *input, size_t count, InkSettings settings, int finished, InkKnot *output);
#ifdef __cplusplus
}
#endif
