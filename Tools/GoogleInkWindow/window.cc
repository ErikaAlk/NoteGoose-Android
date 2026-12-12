#include "GoogleInkWindow.h"
#include "ink/strokes/internal/stroke_input_modeler.h"
#include <cmath>
#include <optional>
#include <vector>

struct NGInkWindow {
    ink::strokes_internal::StrokeInputModeler model;
    std::optional<ink::StrokeInput> last;
    std::vector<NGWindowPoint> output;
    size_t stable = 0;
    bool ended = false;
};

NGInkWindow *ng_window_create(double window_ms) {
    if (!std::isfinite(window_ms) || window_ms <= 0 || window_ms > 100) return nullptr;
    auto *window = new NGInkWindow;
    ink::BrushFamily::SlidingWindowModel settings;
    settings.window_size = ink::Duration32::Millis(window_ms);
    window->model.StartStroke(settings,.1f);
    return window;
}
void ng_window_destroy(NGInkWindow *window) { delete window; }

int ng_window_extend(NGInkWindow *window,const NGWindowPoint *points,int count,int finished,
                        const NGWindowPoint **path,int *size) {
    if (!window || window->ended || !path || !size || count < 0 || (!points && count)) return 1;
    ink::StrokeInputBatch batch;
    for (int i=0;i<count;++i) {
        const auto& p = points[i];
        if (!std::isfinite(p.x) || !std::isfinite(p.y) || !std::isfinite(p.t) || p.t < 0) return 2;
        ink::StrokeInput input{.tool_type=ink::StrokeInput::ToolType::kStylus,
            .position={float(p.x),float(p.y)},.elapsed_time=ink::Duration32::Seconds(p.t)};
        if (window->last && input.position==window->last->position &&
            input.elapsed_time==window->last->elapsed_time) continue;
        if (!batch.Append(input).ok() || (window->last && input.elapsed_time<window->last->elapsed_time)) return 3;
        window->last=input;
    }
    if (!batch.IsEmpty()) {
        window->model.ExtendStroke(batch,{},window->last->elapsed_time);
        const auto centers=window->model.GetModeledInputs();
        window->output.resize(window->stable);
        for (const auto& c: centers.subspan(window->stable))
            window->output.push_back({c.elapsed_time.ToSeconds(),c.position.x,c.position.y});
        window->stable=window->model.GetState().stable_input_count;
    }
    if (finished) { window->model.FinishStrokeInputs(); window->ended=true; }
    *path=window->output.data();
    *size=static_cast<int>(window->output.size());
    return window->output.empty() ? 4 : 0;
}
