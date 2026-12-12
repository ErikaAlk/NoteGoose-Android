// One response per direct pinch. Explicit zoom and restored reading positions bypass it.
struct FitWidthPinch {
    private var captured = false

    mutating func attraction(scale: Double, fit: Double) -> Double {
        guard fit > 0, scale > 0 else { return 0 }
        let distance = abs(scale / fit - 1)
        if distance <= 0.035 { captured = true }
        if distance >= 0.12 { captured = false }
        // Enter precisely, then allow a longer finger movement before the paper leaves fit.
        // The curves meet at both state transitions, including when fingers reverse direction.
        let hold = captured ? 0.058 : 0.035
        let free = captured ? 0.12 : 0.075
        let t = min(1, max(0, (distance - hold) / (free - hold)))
        return 1 - t*t*(3 - 2*t)
    }
}
