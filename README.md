<h1 align="center">BMS — ECM Parameter Extraction & Kalman Filter Design</h1>

<p align="center">
  <img src="https://img.shields.io/badge/MATLAB-R2020a%2B-blue?logo=matlab&logoColor=white"/>
  <img src="https://img.shields.io/badge/Battery-Li--Ion-green"/>
  <img src="https://img.shields.io/badge/Filter-Extended%20Kalman-orange"/>
  <img src="https://img.shields.io/badge/Status-Academic%20Project-lightgrey"/>
</p>

> **Academic project** — PUC-SP · Engenharia de Sistemas Ciber-Físicos · 2025

---

## Overview

MATLAB pipeline for **Battery Management System (BMS)** parameter identification using pulse-discharge experiments on Li-Ion cells. Extracts the full **Equivalent Circuit Model (ECM)** parameter set and computes the process noise covariance matrix **Q** required for a **Kalman filter** state estimator.

```
Pulse-discharge data  ──►  ECM extraction (R0, R1, C1, τ)
                       ──►  OCV-SOC curve fitting
                       ──►  Kalman Q & R matrices
                       ──►  Pole-placement observer design
```

---

## Repository Structure

```
bms-ecm-kalman/
├── src/
│   ├── ECM_Extraction_and_Q.m        # Main ECM extraction function
│   └── BMS_PulseDischarge_Preprocessing.m  # Data preprocessing pipeline
├── data/
│   └── Discharge_Pulse.xlsx          # Sample pulse-discharge dataset
├── results/
│   └── .gitkeep                      # Output directory (plots, CSV, MAT)
├── docs/
│   └── theory.md                     # ECM theory and algorithm explanation
└── README.md
```

---

## Technical Background

### Equivalent Circuit Model (ECM)

The cell is modeled as:

```
  R0          R1
──┤├────┬────┤├────┬──
        │         │
       ─┴─       ─┴─
       C1        OCV(SOC)
       ─┬─       ─┬─
        │         │
────────┴─────────┴──
```

| Parameter | Description                    |
|-----------|--------------------------------|
| R0        | Internal ohmic resistance (Ω)  |
| R1        | Polarization resistance (Ω)    |
| C1        | Diffusion capacitance (F)      |
| τ = R1·C1 | RC time constant (s)           |
| OCV(SOC)  | Open-circuit voltage curve     |

### Parameter Extraction Method

Parameters are identified from **pulse-discharge tests** at multiple SOC setpoints:

1. **Rest detection** — median-filtered current mask (|I| ≤ 0.5 A)
2. **Pulse segmentation** — transition detection at rest/discharge boundaries
3. **R0 estimation** — instantaneous voltage drop at pulse start: `R0 = ΔV_ab / I`
4. **R1 estimation** — voltage relaxation at pulse end: `R1 = ΔV_bc / I`
5. **τ estimation** — 63.2% relaxation point: `τ = t_d - t_b`
6. **OCV-SOC curve** — PCHIP spline fit over rest-period voltages

### Kalman Filter Matrices (Q & R)

- **R (measurement noise)** — estimated from voltage variance during rest segments
- **Q (process noise)** — computed via numerical Jacobian + Monte Carlo propagation of parameter uncertainty

### Observer Design

A state observer is designed via pole-placement (Ackermann's formula) on the linearized ECM state-space model:

```
x = [V_C1; SOC]
A = [-1/(R1·C1)  0]    B = [-1/C1]
    [0            0]        [-1/(3600·Cn)]
C = [-1  b1_k]          D = R0
```

---

## How to Use

1. Place your pulse-discharge data in `data/` (columns: `Time`, `Corrente_A`, `Media_Celula`, `SOC_total__`)
2. Open MATLAB and navigate to the project root
3. Run the main script:

```matlab
% Option 1: use the preprocessing pipeline
run('src/BMS_PulseDischarge_Preprocessing.m')

% Option 2: call the extraction function directly
opts.cn = 2;           % nominal capacity [Ah]
opts.plotOn = true;
opts.ocvFitMethod = 'spline';
res = ecm4cell_process('data/Discharge_Pulse.xlsx', opts);
```

4. Outputs are saved to `results/`:
   - `rest_segments_stats.csv` — rest period statistics
   - `R_params.mat` — ECM resistance/capacitance parameters
   - `Q_estimates.mat` — Kalman process noise matrices
   - `pulse_R_params.csv` — per-pulse parameter table

---

## Requirements

- MATLAB R2020a or newer
- No extra toolboxes required (Signal Processing Toolbox optional)
- Git LFS recommended for large `.mat` / `.xlsx` files

---

## References

- Plett, G. L. (2015). *Battery Management Systems, Volume I: Battery Modeling*. Artech House.
- He, H. et al. (2011). Evaluation of lithium-ion battery equivalent circuit models for state of charge estimation. *Energies*, 4(4), 582–598.

