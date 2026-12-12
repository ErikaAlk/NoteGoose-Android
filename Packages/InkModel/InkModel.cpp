#include "InkModel.h"
#include <algorithm>
#include <cmath>
#include <vector>
#include <optional>

namespace {
struct Position { double x, y; };

// Both lookup distances increase monotonically along the stroke.
Position atDistance(const InkInput *in, const std::vector<double> &arc,
                    double target, size_t &index) {
    while (index + 1 < arc.size() && arc[index + 1] <= target) ++index;
    if (index + 1 == arc.size()) return {in[index].x, in[index].y};
    const double t = (target - arc[index]) / (arc[index + 1] - arc[index]);
    return {in[index].x + t * (in[index + 1].x - in[index].x),
            in[index].y + t * (in[index + 1].y - in[index].y)};
}

void stabilize(const InkInput *in, size_t count, InkSettings s, InkKnot *out) {
    if (count < 3 || s.smoothing == 0) return;
    std::vector<double> arc(count);
    for (size_t i = 1; i < count; ++i)
        arc[i] = arc[i-1] + std::hypot(in[i].x - in[i-1].x, in[i].y - in[i-1].y);

    const bool averageWindow = s.nib == InkAveragedFountain || s.nib == InkContactFountain || s.nib == InkMeasuredFountain;
    // Integral of the piecewise-linear input along its arc, relative to the
    // first contact. Subtracting integrals gives a sample-density-independent mean.
    std::vector<Position> integral;
    if (averageWindow) {
        integral.resize(count);
        for (size_t i = 1; i < count; ++i) {
            const double ds = arc[i] - arc[i-1];
            integral[i] = {integral[i-1].x + ds * ((in[i-1].x-in[0].x) + (in[i].x-in[0].x)) * .5,
                           integral[i-1].y + ds * ((in[i-1].y-in[0].y) + (in[i].y-in[0].y)) * .5};
        }
    }
    auto area = [&](size_t index, double target, Position endpoint) -> Position {
        const double ds = target - arc[index];
        return {integral[index].x + ds * ((in[index].x-in[0].x) + (endpoint.x-in[0].x)) * .5,
                integral[index].y + ds * ((in[index].y-in[0].y) + (endpoint.y-in[0].y)) * .5};
    };
    size_t left = 0, right = 0;
    for (size_t i = 1; i + 1 < count; ++i) {
        // Use page points so event density, speed and canvas zoom do not set the window.
        const double span = std::min({averageWindow ? 3.6 : 2.6, arc[i], arc.back() - arc[i]});
        if (span <= 0) continue;
        const auto a = atDistance(in, arc, arc[i] - span, left);
        const auto c = atDistance(in, arc, arc[i] + span, right);
        const double ax = in[i].x - a.x, ay = in[i].y - a.y;
        const double cx = c.x - in[i].x, cy = c.y - in[i].y;
        const double lengths = std::hypot(ax, ay) * std::hypot(cx, cy);
        if (lengths < 1e-10) continue;
        const double cosine = (ax * cx + ay * cy) / lengths;
        // Taper correction between roughly 25 and 65 degrees. A protective
        // corner setting of one preserves the vertex of a hook or right angle.
        const double bend = std::clamp((.91 - cosine) / (.91 - .42), 0., 1.);
        double dx = (cx - ax) * .5, dy = (cy - ay) * .5;
        double strength = s.smoothing, limit = .33 * span;
        if (averageWindow) {
            const auto lo = area(left, arc[i] - span, a);
            const auto hi = area(right, arc[i] + span, c);
            dx = (hi.x - lo.x) / (2*span) - (in[i].x - in[0].x);
            dy = (hi.y - lo.y) / (2*span) - (in[i].y - in[0].y);
            strength = s.smoothing * (2 - s.smoothing);
            limit = .45 * span;
        }
        const double offset = std::hypot(dx, dy);
        if (offset == 0) continue;
        const double gain = strength * (1 - s.corner * bend)
                          * std::min(1., limit / offset);
        out[i].x += gain * dx;
        out[i].y += gain * dy;
    }
}
} // namespace
void ink_model(const InkInput *in, size_t count, InkSettings s, int finished, InkKnot *out) {
    if (!in || !out) return;
    const bool spatialFilter = s.nib == InkStabilizedFountain || s.nib == InkAveragedFountain || s.nib == InkContactFountain || s.nib == InkMeasuredFountain;
    const bool writingFountain = s.nib == InkWritingFountain || spatialFilter;
    double distance = 0, filteredForce = writingFountain ? .2 : .65;
    // A Pencil sample has altitude even when UIKit has no usable force yet.
    // Preserve the historical finger fallback and the ordinary filter state.
    const bool missingStart = count && in[0].altitude >= 0 && in[0].pressure < 0;
    bool unknownContact = missingStart && (s.nib == InkContactFountain || s.nib == InkMeasuredFountain);
    const bool measuredContact = missingStart && s.nib == InkMeasuredFountain;
    std::optional<double> measuredForce;
    double observedPeak = 0;
    double spread = .28;
    for (size_t i = 0; i < count; ++i) {
        const auto &a = in[i ? i - 1 : 0], &b = in[i];
        const auto &c = in[std::min(i + 1, count - 1)];
        const double dx = b.x - a.x, dy = b.y - a.y;
        const double length = std::hypot(dx, dy);
        const double speed = length / std::max(0.001, b.t - a.t);
        distance += length;
        double x = b.x, y = b.y;
        const double next = std::hypot(c.x - b.x, c.y - b.y);
        if (!spatialFilter && s.smoothing > 0 && length > 0 && next > 0) {
            const double cosine = (dx * (c.x - b.x) + dy * (c.y - b.y)) / (length * next);
            const double corner = std::clamp(1 - cosine, 0., 1.);
            const double weight = s.smoothing * (1 - s.corner * corner) / (1 + speed / 1000.);
            // Arc-length weighted chord avoids shifting straight nonuniform samples.
            const double fraction = length / (length + next);
            x += weight * (a.x + fraction * (c.x - a.x) - x);
            y += weight * (a.y + fraction * (c.y - a.y) - y);
        }
        if (s.nib == InkMarker) {
            out[i] = {x, y, s.width * .5};
            continue;
        }
        if (b.pressure >= 0) {
            double alpha = i ? -std::expm1(-std::max(0., b.t - a.t) / .012) : 1;
            filteredForce += alpha * (b.pressure - filteredForce);
            if (measuredContact && distance < s.width) {
                if (measuredForce) *measuredForce += alpha * (b.pressure - *measuredForce);
                else measuredForce = b.pressure;
            }
        }
        double contactForce = filteredForce;
        if (unknownContact) {
            observedPeak = std::max(observedPeak, b.pressure);
            contactForce = std::min(filteredForce, observedPeak);
            if (b.pressure >= 0 && filteredForce <= observedPeak) unknownContact = false;
        }
        // The tip has a finite base footprint. A missing pressure contributes
        // no modulation; it never seeds the measured-pressure filter.
        double force = std::pow(contactForce, s.pressureCurve);
        if (measuredContact && distance < s.width) {
            const double measured = measuredForce ? std::pow(*measuredForce, s.pressureCurve) : 0;
            // Match the existing body exactly after one nominal nib width of
            // travel. The Hermite blend has zero slope at either boundary.
            const double u = distance / s.width;
            const double bodyWeight = u * u * (3 - 2 * u);
            force = measured + bodyWeight * (force - measured);
        }
        double radius = .5 * s.width;
        switch (s.nib) {
            case InkGraphite: {
                const double side = b.altitude < 0 ? 0 : std::max(0., std::cos(std::clamp(b.altitude,0.,1.5707963267948966)));
                radius *= (.24 + .76*force) * (1 + 1.8*side*side);
                break;
            }
            case InkBristle: {
                // Soft hairs spread under load and spring back during lift.
                // The finite contact tip also leaves a mark when pressure is unavailable.
                const double load = b.pressure < 0 ? (i ? spread : .28)
                                                  : std::pow(b.pressure, s.pressureCurve);
                if (i == 0) spread = load;
                else {
                    const double seconds = std::max(0., b.t-a.t);
                    const double recovery = load < spread ? .010 : .024;
                    const double travel = length / std::max(.25,s.width*.45);
                    spread += -std::expm1(-seconds/recovery - travel) * (load-spread);
                }
                radius *= .065 + .935*spread;
                break;
            }
            case InkBallpoint: radius *= .78 + .22 * force; break;
            case InkFountain: radius *= .13 + .87 * force; break;
            case InkWritingFountain:
            case InkStabilizedFountain:
            case InkAveragedFountain:
            case InkContactFountain:
            case InkMeasuredFountain: {
                // Keep light contact legible and leave room for the counters
                // of small handwritten characters even when force peaks.
                radius *= .20 + .62 * force;
                break;
            }
            default: radius *= .27 + .73 * force; break;
        }
        radius *= 1 - s.velocity * std::min(1., speed / 1200.);
        radius *= 1 - s.taper * .55 * std::exp(-distance / s.width);
        if (!writingFountain && s.nib != InkBristle && s.nib != InkGraphite && finished && count > 2 && i + 1 == count) radius *= 1 - .75 * s.taper;
        out[i] = {x, y, std::max(.06, radius)};
    }
    if (spatialFilter) stabilize(in, count, s, out);
}

int ink_marker_is_straight(const InkKnot *knots, size_t count, double width) {
    if (count < 3) return 0;
    const double dx = knots[count-1].x - knots[0].x, dy = knots[count-1].y - knots[0].y;
    const double chord = std::hypot(dx, dy);
    if (chord < 2 * width) return 0;
    const double ux = dx / chord, uy = dy / chord, radius = width / 2;
    double furthest = 0;
    for (size_t i = 1; i < count; ++i) {
        const double x = knots[i].x - knots[0].x, y = knots[i].y - knots[0].y;
        const double along = x * ux + y * uy;
        if (std::abs(x * uy - y * ux) > radius || furthest - along > radius) return 0;
        furthest = std::max(furthest, along);
    }
    return 1;
}
