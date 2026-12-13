#include <jni.h>
#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>
#include "GoogleInkWindow.h"
#include "InkModel.h"

// 每个输入样本携带页面坐标、相对时间、压力和仰角。轨迹修正只改变中心线。
extern "C" JNIEXPORT jdoubleArray JNICALL
Java_click_erikaalk_notegoose_Pen_model(JNIEnv* env, jobject, jdoubleArray raw, jint size,
        jint nib, jdouble width, jdouble smoothing, jdouble velocity, jdouble corner,
        jdouble curve, jdouble taper, jboolean finished) {
    if (size <= 0 || size > env->GetArrayLength(raw) / 5 || nib < 0 || nib > InkMeasuredFountain) {
        env->ThrowNew(env->FindClass("java/lang/IllegalArgumentException"), "笔迹输入无效");
        return nullptr;
    }
    std::vector<double> values(size * 5);
    env->GetDoubleArrayRegion(raw, 0, size * 5, values.data());
    std::vector<InkInput> input(size);
    for (int i = 0; i < size; i++) {
        const double* p = &values[5 * i];
        input[i] = {p[0], p[1], p[2], p[3], p[4]};
    }
    std::vector<InkKnot> knots(size);
    const bool fountain = nib == InkMeasuredFountain && smoothing > 0;
    ink_model(input.data(), size, {width, fountain ? 0. : smoothing, velocity, corner,
              curve, taper, static_cast<InkNib>(nib)}, finished, knots.data());
    if (fountain) {
        std::unique_ptr<NGInkWindow, decltype(&ng_window_destroy)> window(
            ng_window_create(20 * smoothing / .72), ng_window_destroy);
        std::vector<NGWindowPoint> batch;
        for (const auto& p : input) batch.push_back({p.t, p.x, p.y});
        const NGWindowPoint* path = nullptr;
        int count = 0;
        if (ng_window_extend(window.get(), batch.data(), size, finished, &path, &count) || count < 1) {
            env->ThrowNew(env->FindClass("java/lang/IllegalArgumentException"), "钢笔轨迹无效");
            return nullptr;
        }
        std::vector<InkKnot> centers;
        centers.reserve(count);
        int j = 0;
        for (int i = 0; i < count; i++) {
            const auto& p = path[i];
            while (j + 1 < size && input[j + 1].t <= p.t) ++j;
            double r = knots[j].radius;
            if (j + 1 < size && p.t > input[j].t)
                r += (knots[j+1].radius - r) * (p.t - input[j].t) / (input[j+1].t - input[j].t);
            centers.push_back({p.x, p.y, r});
        }
        for (int i = 1; input[0].altitude >= 0 && i < size; i++) {
            if (std::hypot(input[i].x-input[0].x, input[i].y-input[0].y) > .1) break;
            if (input[i].pressure >= 0) centers[0].radius = std::max(centers[0].radius, knots[i].radius);
        }
        knots.swap(centers);
    }
    values.clear();
    for (const auto& p : knots) values.insert(values.end(), {p.x, p.y, p.radius});
    auto result = env->NewDoubleArray(values.size());
    if (result) env->SetDoubleArrayRegion(result, 0, values.size(), values.data());
    return result;
}
