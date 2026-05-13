# ECM Theory & Algorithm Notes

## 1. Pulse-Discharge Test Protocol

The test applies a constant-current discharge pulse (typically C/2 or C/5) for a fixed duration,
followed by a rest period long enough for the cell to reach near-equilibrium (OCV).
This sequence is repeated at multiple SOC points (e.g., 90%, 80%, ..., 10%).

## 2. Voltage Response Regions

```
V
│         Va ─────────────────────
│                   Vc ───────────
│     Vb ─┐         ↑ relaxation
│         └──────── Vd (63.2% point)
└──────────────────────────────── t
     │    │         │
     ta   tb        tc
```

- **a→b**: Before and at pulse start  → ΔV = R0·I (instantaneous drop)
- **b→c**: During pulse (RC transient) → V_C1 charges up
- **c→d**: Rest period relaxation     → exponential decay with τ = R1·C1

## 3. OCV-SOC Fit Methods

| Method   | Pros                          | Cons                     |
|----------|-------------------------------|--------------------------|
| Linear   | Simple                        | Poor accuracy             |
| Poly5    | Good global fit               | Oscillations at extremes  |
| PCHIP    | Monotone, exact at nodes      | Needs enough data points  |

## 4. Kalman Filter Integration

The extracted parameters feed directly into an Extended Kalman Filter (EKF):

```
State vector: x = [V_C1, SOC]^T
Measurement: y = V_terminal

Prediction:
  x̂(k+1) = A·x̂(k) + B·I(k)
  P(k+1)  = A·P(k)·A^T + Q

Update:
  K = P·C^T · (C·P·C^T + R)^{-1}
  x̂ = x̂ + K·(y - ŷ)
  P = (I - K·C)·P
```

Process noise Q governs how much the filter trusts the model vs. the measurement.
