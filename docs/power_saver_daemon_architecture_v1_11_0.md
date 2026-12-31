# Power Saver Daemon: Complete Architecture (v1.11.0)

## Overview: Dual-Stage Intelligent Switching Architecture

The Power Saver Daemon (`psd`) implements a **two-stage decision architecture** combining predictive pattern recognition with adaptive threshold-based control:

- **Stage 1 (Proactive)**: Recognizes recurring workload patterns (`HITS >= 2`, `>= 90%` similarity) in real time and initiates profile transitions before threshold lag accumulates.
- **Stage 2 (Reactive Fallback)**: Uses adaptive thresholds, volatility-calibrated hysteresis, and progressive CPU core gating when no learned pattern matches.

---

## Functional Schema: Dual-Stage Switching Architecture

The diagram is a historical overview; the text below describes the current implementation and takes precedence where details differ.

![Dual-Stage Switching Architecture](psd-Complete-Dual-Stage-Workflow-(v1-11-0).svg)

---

## Pattern Learning for All Profiles

The daemon learns and manages workload sequences for **all three power profiles (`SAV`, `BAL`, `PRF`)**:

1. **Learning for All Targets**: Threshold-based transitions can submit the preceding lag sequence for the target profile. Periodic learning also submits the current long-term sequence for the current profile. Proactive and manual transitions do not themselves submit a new candidate; sequences shorter than four samples are discarded.
2. **Proactive Triggers Across All States**: Once a candidate pattern is confirmed (`HITS >= 2`), it can trigger proactive switches from any current state—including exits from `SAV` (which immediately unlock all CPU cores before switching).
3. **Deduplication & Bounded Growth**: On startup, `cleanup_permanent_patterns 20` merges near-duplicate permanent patterns (`>= 90%` similarity, same target profile) by summing their hit counts and retains the **top 20 highest-hit patterns per profile**.
4. **Threshold Safety Net**: Stage 2 threshold logic handles novel, unlearned, or non-recurring workloads immediately from day one.

---

## Stage 1: Proactive Pattern Matching (Priority)

### How Pattern Matching Works

At an adaptive sampling update, once the rolling ring buffer `switch_buf` holds at least `SAV_DYNAMIC_SAMPLES` rolling lag averages (default `4`; the buffer holds at most `10`):

1. **Active Across All States (Including `SAV`)**
   ```bash
   if [ "$switch_buf_count" -ge "$SAMPLES" ] && [ "$SAMPLES" -gt 0 ]; then
       predicted=$(predict_upcoming_switch "$switch_buf" "$last_state")
       # ...
   fi
   ```
   **Immediate Core Pre-Activation on `SAV` Exit:** When a proactive match triggers a switch out of `SAV` (`last_state = "SAV"` and `predicted_profile != "SAV"`), `scale_cpu_cores "100" "$predicted_profile"` immediately unlocks all CPU cores before applying the target profile.

2. **Similarity Matching with Tolerance**
   `calculate_candidate_similarity()` compares `switch_buf` against stored permanent patterns element-by-element across the overlapping sample length with a **±3 score tolerance** per sample:
   ```text
   Current buffer (4 samples): [3, 4, 5, 4]
   Permanent patterns (HITS >= 2 required):
     - Pattern 1: [3,3,3,3,2,0,0,4,8,10]  HITS=2 → BAL
     - Pattern 2: [8,7,7,4,5,4,3,3,3,22]  HITS=2 → BAL
     - Pattern 3: [1,0,1,3,3,3,2,2,1,2]   HITS=3 → SAV

   Comparison (±3 tolerance per sample):
     vs Pattern 1: [3,4,5,4] vs [3,3,3,3] → diffs [0,1,2,1] (all <= 3) → 100% match (>= 90%) ✓
     vs Pattern 2: [3,4,5,4] vs [8,7,7,4] → diffs [5,3,2,0] → 75% match (< 90%) ✗

   Result: Pattern 1 matched at 100% similarity, HITS >= 2 → PROACTIVE SWITCH TO BAL
   ```

3. **Safety & Oscillation Guards**
   - **Confidence Floor**: Pattern must have `HITS >= 2` and `>= 90%` similarity.
   - **Target Check**: Pattern target profile must differ from `last_state`.
  - **Duplicate Trigger Branch**: The caller contains a branch for a repeated pattern targeting the current state, but `predict_upcoming_switch()` skips current-profile patterns, so that branch is not reached through the normal predictor path.
   - **Low-Battery Override**: If battery capacity is `< 20%`, a proactive `PRF` target is automatically capped to `BAL`.
   - **State Commit**: Increments pattern `HITS` and `PROACTIVE_SWITCHES`, resets `switch_buf`, updates `last_proactive_pattern_num`, and saves state immediately.

### Pattern Promotion & Normalization

All patterns are normalized to **exactly 10 samples** (`check_and_manage_candidates`):
- Sequences with `< 4` samples are discarded as noise.
- Sequences longer than 10 samples are trimmed to the last 10 (`tail -n 10`) to capture the critical transition window.
- Sequences with `4–9` samples are right-padded with `0` to reach 10 samples (representing rapid escalation).

```text
1st Occurrence (at threshold switch or learning cycle):
  Normalized 10-sample sequence + target profile
  → Checked against permanent patterns (>= 90% → increment HITS)
  → Checked against candidates (>= 90% → promote to permanent with HITS=2)
  → Otherwise stored in /var/lib/psd/candidates.conf (if no duplicate candidate >= 90%)

2nd Occurrence:
  Matches existing candidate (>= 90%, same target profile)
  → Promoted to HIT_PATTERN_N in /var/lib/psd/psd-state.conf with HITS=2
  → Removed from candidates.conf

3rd+ Occurrence:
  Matches permanent HIT_PATTERN (>= 90%)
  → Increments HITS (3, 4, 5, ...)
```

These are matching submissions, not necessarily independent transitions: the periodic learning cycle can submit long-term samples without a profile switch.

---

## Stage 2: Threshold-Based Switching (Fallback)

Executes only if **Stage 1 did not match** (`proactive_matched == 0`).

### Adaptive Threshold & Volatility Auto-Calibration

The daemon maintains cumulative load distribution buckets (`CUMULATIVE_BUCKET_0_5`, `5_10`, `10_15`, `15_20`, `20plus`) updated at every `SAV_DYNAMIC_INTERVAL` (default `2s`).

1. **Optimal Base Threshold (`calculate_optimal_sav_threshold`)**:
   - `< 5` cumulative samples: defaults to `5`.
   - `>= 70%` of samples in `0–5`: `optimal_low = 10`
   - `>= 75%` of samples in `0–10`: `optimal_low = 13`
   - `>= 75%` of samples in `0–15`: `optimal_low = 16`
   - Otherwise: `optimal_low = 9`

2. **Volatility Offset (`calculate_optimal_threshold_offset`)**:
   Measures concentration in the dominant bucket:
   - `>= 70%` concentration (stable workload): `optimal_offset = 8`
   - `>= 50%` concentration (moderate spread): `optimal_offset = 12`
   - `< 50%` concentration (volatile workload): `optimal_offset = 16`

3. **Auto-Calibrated Dynamics (`adapt_dynamic_thresholds`)**:
   ```bash
   # Derived from optimal_offset:
   #   offset <= 8  -> HYST=5,  SAV_DYNAMIC_SWITCH_DELTA=4, MIND=4
   #   offset <= 12 -> HYST=7,  SAV_DYNAMIC_SWITCH_DELTA=5, MIND=6
   #   offset >  12 -> HYST=10, SAV_DYNAMIC_SWITCH_DELTA=7, MIND=8

   # Core scaling step aligned with optimal_low:
   CORE_SCALE_STEP = max(2, optimal_low / 3)

   # High threshold (PRF) adapted from heavy-load share (20plus bucket, when >= 50 samples):
   #   >= 20% heavy -> thr_high = 65
   #   >= 10% heavy -> thr_high = 70
   #   <  10% heavy -> thr_high = 75
   ```

4. **Real-Time Adaptive Band (`adapt_thr_low` / `adapt_thr_high`)**:
   ```bash
     min_low_floor = max(8, optimal_low * 75 / 100)
     adapt_thr_low = max(longterm_avg - SAV_DYNAMIC_THRESHOLD_OFFSET, min_low_floor)
     adapt_thr_high = min(longterm_avg + SAV_DYNAMIC_THRESHOLD_OFFSET, 95)
     adapt_thr_low = max(adapt_thr_low, 5)
     if adapt_thr_low >= adapt_thr_high:
       adapt_thr_low = max(adapt_thr_high - 10, 5)
   ```

     The ten-point adjustment is applied only when the bounds overlap; it is not a guaranteed minimum gap in every case.

### Profile Selection & Asymmetric Hysteresis

```bash
if [ "$proactive_matched" -eq 0 ]; then
    target="$last_state"

    if [ "$longterm_avg" -lt "$use_thr_low" ]; then
        if [ "$avg" -lt $((use_thr_low + HYST)) ]; then
            target="SAV"
        elif [ "$avg" -gt "$use_thr_high" ]; then
            target="PRF"
        fi
    elif [ "$longterm_avg" -gt "$use_thr_high" ]; then
        if [ "$last_state" != "PRF" ] && [ "$avg" -gt "$use_thr_low" ]; then
            target="PRF"
        fi
    else
        if [ "$last_state" = "SAV" ]; then
            [ "$avg" -lt $((use_thr_low + HYST)) ] && target="SAV"
        elif [ "$last_state" = "PRF" ]; then
            [ "$avg" -gt $((use_thr_high - HYST)) ] && target="PRF"
        else
            if [ "$avg" -lt "$use_thr_low" ]; then
                target="SAV"
            elif [ "$avg" -gt "$use_thr_high" ]; then
                target="PRF"
            fi
        fi
    fi
fi
```

### Stage 2 Transition Guards

Before committing a threshold switch, the following checks apply in order:
1. **Cooldown & Score Delta**: Requires a different target, `now - last_change >= MIND`, and `|avg - last_profile_score| >= SAV_DYNAMIC_SWITCH_DELTA`. When `last_profile_score` is zero, the code uses the configured delta directly.
2. **Progressive Core Ramp Gate (`SAV` Exit)**: While in `SAV`, `scale_cpu_cores "$avg" "SAV"` runs every loop. A switch is held until `SAV_ALL_CORES_ACTIVE == 1`, unless `target == "PRF"` or `avg >= thr_high` triggers an emergency core unlock.
3. **Extreme Jump Drift Guard**: Direct `SAV ↔ PRF` transitions are suppressed when `|avg - longterm_avg| >= 8`.
4. **Battery Capacity Cap**: If battery capacity `< 20%` and `target == "PRF"`, changes the target to `"BAL"` before applying it.

---

## Dynamic Learning Cycle

Runs every `optimal_update_interval` seconds (initialized from `SAV_DYNAMIC_LONGTERM_PERIOD`, rounded up to 60s multiples).

### Phase 1: EVALUATE (`evaluate_prediction`)

Compares `prediction_avg` against actual `longterm_avg`. Evaluation severity scales across **four sample-count milestones** based on cumulative bucket totals:

| Stage | Sample Threshold | Correct (absolute error ≤ 3) | Wrong (absolute error = 4) | Severe (absolute error ≥ 5) |
|---|---|---|---|---|
| **early** | `>= period / interval / 8` | `+5%` confidence | `-10%` confidence | `-20%` confidence |
| **mid** | `>= period / interval / 4` | `+10%` confidence | `-15%` confidence | `-25%` confidence |
| **late** | `>= period / interval / 2` | `+15%` confidence | `-20%` confidence | `-30%` confidence |
| **full** | `>= period / interval` | `+20%` confidence | `-25%` confidence | `-35%` confidence |

### Phase 2: CALCULATE

Recalculates `optimal_low` and `optimal_offset` from cumulative bucket history (`CUMULATIVE_BUCKET_0_5` .. `CUMULATIVE_BUCKET_20plus`).

### Phase 3: PREDICT (`make_prediction`)

Computes `trend = longterm_avg - previous_cycle_avg`, or zero when no previous cycle exists. For `|trend| >= 3`, the candidate adds `trend * trend_confidence / 100`; it then adds the learned bias and clamps the result to 0–95. The reference forecast is the current `longterm_avg`, also clamped to 0–95.

Both forecasts are evaluated against the same subsequent measurement. After five comparisons, the candidate is used only while its exponentially weighted absolute error (75% previous error, 25% latest error) is lower than the reference's; otherwise the reference is used. The candidate continues to be evaluated in shadow mode while the reference is selected.

Two consecutive candidate errors outside ±3 in the same direction start adjusting the bias by one quarter of the latest signed error, with each error capped at ±20 and the bias capped at ±10 points. An error within ±3 resets the streak and reduces the bias by 10%. Bias and comparison statistics persist across restarts; outstanding forecasts and consecutive-cycle history do not. Forecasts are evaluated only after a new observation, and manual override resets the pending forecast and cycle history.

### Phase 4: ADAPT & PERSIST

- Once `prediction_total >= 3`, `optimal_update_interval` scales with `trend_confidence` (rounded up to 60s):
  - `>= 75%` → `SAV_DYNAMIC_LONGTERM_PERIOD * 4 / 2`
  - `>= 50%` → `SAV_DYNAMIC_LONGTERM_PERIOD * 3 / 2`
  - `>= 25%` → `SAV_DYNAMIC_LONGTERM_PERIOD * 1 / 2`
  - `< 25%` → `SAV_DYNAMIC_LONGTERM_PERIOD * 2 / 3`
- Runs `adapt_dynamic_thresholds()` to update `HYST`, `SAV_DYNAMIC_SWITCH_DELTA`, `MIND`, `CORE_SCALE_STEP`, and `thr_high`.
- Evaluates `longterm_buf` via `check_and_manage_candidates()` and saves all state via `save_psd_state()`.

---

## Real-Time Execution & Adaptive Sampling Loop

1. **Lag Score Calculation (`get_lag_score`)**:
   - Reads `/proc/stat` deltas (CPU busy % and I/O wait %) and `/proc/loadavg` (1-minute load excess above core count when `lag_score > 50`).
   - Maps load piecewise to `0–100`, adds `iowait_pct / 2` when `iowait_pct > 10%`, and adds up to `+15` load bonus.
   - Reads `/dev/cpu_dma_latency` (`get_pm_qos_requirement`): if an application requests strict DMA latency (`>100ms` → `15`, `10–100ms` → `50`, `<10ms` → `85`), raises `pct` to at least that floor.
2. **Rolling Window (`sample_buf`)**: Averages the last `SAMPLES` (default `4`) lag scores into `avg`.
3. **Adaptive Loop Sleep (`current_interval`)**:
  - Rapid load spike (`delta_avg > 20`): `1s`. Also uses `1s` when the average rises toward `thr_high - HYST` from within 20 points, or falls at/below `thr_low - HYST` within 20 points.
   - Moderate load increase (`delta_avg > 10`): `2s`
   - Mild load increase (`delta_avg > 5`): `3s`
   - Rapid load drop (`delta_avg < -15`): `INTERVAL + 2`
   - Default: `INTERVAL` (`2s`)
4. **AC Power Check**: Polls battery/AC status every `2 * INTERVAL`. On AC detection, the loop checks for the Esc full-charge request and exits `0`; the exit trap runs `cleanup_daemon`. Separately, the udev rule requests a systemd service stop on AC, whose `psd stop` path checks Esc before signalling the daemon and applies `PRF` if AC is present (or `SAV` on battery). The loop's own AC branch does not directly apply `PRF`.

---

## CPU Core Management via Cgroups v2

### Topology-Aware E-Core & SMT Prioritization

`scale_cpu_cores_sav()` inspects `/sys/devices/system/cpu/cpu*/topology/thread_siblings_list` along with `cpu_capacity` (or `base_frequency` / `cpuinfo_max_freq`) to order logical CPUs:
1. **E-Core primary threads** (sorted ascending by capacity/frequency)
2. **P-Core primary threads**
3. **Secondary SMT / Hyper-Threading siblings**

### Profile Scaling Behavior

- **`SAV` (Progressive Scaling)**: Uses `step = CORE_SCALE_STEP` (`max(2, optimal_low / 3)`):
  - `workload < step` → `25%` of cores
  - `workload < step * 2` → `50%` of cores
  - `workload < step * 3` → `75%` of cores
  - `workload >= step * 3` → `100%` of cores (`SAV_ALL_CORES_ACTIVE=1`)
- **`BAL` / `PRF` (Full Activation)**: `scale_cpu_cores()` writes a full `0-N` CPU mask through `write_cpuset_mask()`.

### Cgroup Slice Enforcement & Weights

- Enables `+cpuset +io` in `/sys/fs/cgroup/cgroup.subtree_control` and remounts `/sys/fs/cgroup` with `favordynmods` for fast cgroup updates.
- Writes CPU masks (`write_cpuset_mask`) to both `/sys/fs/cgroup/system.slice/cpuset.cpus` and `/sys/fs/cgroup/user.slice/cpuset.cpus`: selected CPU IDs in `SAV` and a range for `BAL` / `PRF`.
- Configures proportional Cgroup v2 `cpu.weight` and `io.weight` (`user.slice` / `system.slice`):
  - `SAV`: `600` / `400`
  - `BAL`: `500` / `500`
  - `PRF`: `800` / `200`

---

## Desktop Integration & Manual Overrides

The optional `psd-dbus` bridge exposes the `org.freedesktop.UPower.PowerProfiles` and `net.hadess.PowerProfiles` interfaces on the system bus. It maps `SAV` / `BAL` / `PRF` to `power-saver` / `balanced` / `performance`, monitors `/run/psd/active_profile`, and emits D-Bus property changes when the active profile changes.

- **Desktop selection**: While the daemon is running, selecting `balanced` or `performance` writes `BAL` or `PRF` to `/run/psd/manual_override` and sends `SIGUSR2`. Selecting `power-saver` removes the override and resumes automatic control. To prevent feedback loops, a selection already matching the bridge's active profile is normally ignored; an existing override is still removed for `power-saver`.
- **Daemon behavior**: A valid override is applied and pauses the automatic sampling and learning loop. On a manual profile change or when automatic mode resumes, the daemon resets pending prediction and pattern-matching history. When the daemon is stopped, the bridge invokes `psd apply` for desktop selections instead.
- **Application holds**: `HoldProfile` returns a cookie and `ReleaseProfile` removes the hold. `performance` holds take priority over `balanced` holds. If neither is held, the bridge removes the override when the daemon is running; when stopped, it applies `PRF`. It also removes holds when the requesting D-Bus sender disconnects. The hold mechanism shares the override file with desktop selection and does not preserve a separate earlier manual override.

---

## Hardware, Scheduler & Battery Subsystems

### Kernel & Profile Hardware Controls (`build_profile` / `apply_profile`)

| Subsystem | `SAV` | `BAL` | `PRF` |
|---|---|---|---|
| **PM QoS Resume Latency** | `100000 µs` | `10000 µs` | `100 µs` |
| **ACPI Platform Profile** | `low-power` / `cool` / `quiet` | `balanced` | `performance` |
| **PCIe ASPM** | `powersupersave` / `powersave` | `powersave` / `default` | `performance` |
| **CPU Governor** | `powersave` / `schedutil` | `schedutil` / `ondemand` | `performance` / `schedutil` |
| **EPP / EPB** | `power` / `15` | `balance_power` / `6` | `performance` / `0` |
| **Intel P-State Min/Max & Turbo** | `0–100%`, `no_turbo=1`, `hwp_dyn=0` | `0–100%`, `no_turbo=0`, `hwp_dyn=1` | `20–100%`, `no_turbo=0`, `hwp_dyn=1` |
| **AMD Boost / DPM / ABM** | `boost=0`, DPM `auto`, ABM `3` | `boost=1`, DPM `auto`, ABM `1` | `boost=1`, DPM `high`, ABM `0` |
| **VM Dirty Writeback / Laptop Mode** | `6000 cs` / `5` (`< 7.0` kernel) | `3000 cs` / `2` (`< 7.0` kernel) | `1500 cs` / `0` (`< 7.0` kernel) |
| **SATA LPM / Disk Scheduler** | `min_power` / `bfq` (`none` on NVMe) | `med_power_with_dipm` / `mq-deadline` (`none` on NVMe) | `max_performance` / `mq-deadline` (`none` on NVMe) |

Additional startup optimizations:
- **CPU Driver Opmode**: Sets `intel_pstate` / `amd_pstate` status to `active` on battery and `passive` on AC.
- **`sched_ext` Scheduler (`scx_p2dq`)**: Starts `scx_p2dq` if `/sys/kernel/sched_ext` exists (automatically adding `--enable-eas true` on AMD CPUs) and stops it cleanly on daemon exit.
- **Idle Governor & VM Tuning**: Selects `teo` (fallback `menu`) in `cpuidle` and sets `vm.page-cluster=0`, `vm.stat_interval=60`, and `vm.watermark_boost_factor=0`.

### Wireless Idle Management (`manage_wireless_interfaces`)

- Evaluated every `10s` in `BAT` mode independently for `wifi`, `bluetooth`, and `wwan`.
- If a radio has no active connection for `>= 60s`, it is soft-blocked via `rfkill`.
- A connected radio's idle timer is cleared; this does not unblock all radios. On AC cleanup or daemon shutdown, the daemon attempts to unblock all three types.

### Smart Charging & Cumulative Energy Tracking

- **Adaptive Charge Thresholds (`calculate_smart_end_threshold` / `handle_charge_threshold_cycle`)**:
  - Where the first detected battery exposes writable sysfs controls, attempts to enforce `charge_control_start_threshold >= 20` and adjust `charge_control_end_threshold` based on learned discharge depth (`LAST_MIN_CAPACITY`). `SMART_CHARGE_LIMIT` stores the adaptive base, not necessarily a pending 100% target:
    - **Mobile usage** (`DEEP_DISCHARGE_COUNT > SHALLOW_CYCLE_COUNT + 2`, discharges `< 30%`): sets limit to **`90%`** for extra runtime.
    - **Stationary / AC-heavy usage** (`SHALLOW_CYCLE_COUNT > DEEP_DISCHARGE_COUNT + 4`, cycles `> 70%`): sets limit to **`75%`** for maximum battery longevity.
    - **Balanced usage**: sets limit to **`80%`**.
  - At battery-mode startup, compares current charge with the last saved snapshot and counts a charge cycle if an increase is detected. Every `CHARGE_FULL_INTERVAL` detected cycles (default `30`) schedules a `100%` limit. A saved `CHARGE_FULL_INTERVAL` takes precedence over `PSD_CHARGE_FULL_INTERVAL`.
  - **One-Time Full Charge**: `psd fullcharge` creates `/run/psd/force_full_charge` and attempts to set the limit to `100%`. Alternatively, hold **Esc** while connecting AC and until the daemon stops; the AC shutdown handler creates the same flag and attempts to set the limit. The shortcut requires `python3` and read access to a Linux input event device; it checks the current key state without recording events. Connecting AC without Esc does not itself change the existing limit.
  - The flag is consumed by `handle_charge_threshold_cycle()` on a subsequent battery-mode startup. When charging is detected, a pending request is cleared and the adaptive limit is restored before the next cycle's limit is selected. Detection does **not** verify that the battery reached `100%`; actual threshold changes depend on hardware support and write permissions.
- **Per-Profile Energy Accounting (`update_cumulative_energy`)**: Tracks battery `mAh` and `mV` discharge deltas across profile runtime (`TIME_SECONDS_IN_SAV/BAL/PRF`) to compute cumulative `Wh` per profile (`CUMULATIVE_ENERGY_*_WH`), average `Wh/h`, and estimated full-charge battery runtime in `psd status`.
---

## Persistent State Storage & Signals

### State Files

- **`/var/lib/psd/psd-state.conf`**: Stores `LONGTERM_AVG`, `ADAPT_THR_LOW/HIGH`, `OPTIMAL_LOW/OFFSET`, `LAST_STATE`, `TREND_CONFIDENCE`, `PREDICTION_*`, `LEARNING_INTERVAL`, `EVALUATION_STAGE`, `PROACTIVE_SWITCHES`, `CUMULATIVE_BUCKET_*`, `CHARGE_*`, `CUMULATIVE_ENERGY_*_WH`, `TIME_SECONDS_IN_*`, and `HIT_PATTERN_*`.
- **`/var/lib/psd/candidates.conf`**: Stores unconfirmed `SEQUENCE:PROFILE` lines across restarts; redundant candidates (`>= 70%` similar to permanent patterns) are removed at startup via `cleanup_redundant_candidates()`.

### Runtime Signals & Locking

- **In-Memory Caching**: Both state files are cached in RAM (`psd_state_cache`, `candidates_cache`). State saves and ordinary candidate saves use temp files and `mv`; candidate removal during promotion can write directly to `candidates.conf`, so not every candidate update is atomic. The daemon holds a `flock` lock; standalone state or candidate operations acquire a temporary lock when necessary.
- **`SIGHUP`**: Reloads state and candidate caches from disk (`reload_cache`).
- **`SIGUSR1`**: Forces immediate state flush to disk (`save_psd_state`).
- **`SIGUSR2`**: Sets a wakeup flag used when resuming automatic control after a bridge notification.
- **`SIGTERM` / `SIGINT` / `EXIT`**: `SIGTERM` and `SIGINT` request loop shutdown; the `EXIT` trap runs cleanup. It saves learned state if `>= 2` history samples exist and, when CPU topology permits, attempts to restore the full CPU mask and default cgroup weights, unblock wireless interfaces, stop `scx_p2dq`, and remove `/run/psd/psd.pid`. Cleanup does not itself apply `PRF`; profile selection on service stop is handled by `psd stop`.

---

## Default Configuration Parameters

```bash
# Core Real-Time Defaults (psd.in)
SAV_DYNAMIC_INTERVAL=2               # Base loop & bucket sampling interval (seconds)
SAV_DYNAMIC_SAMPLES=4                # Rolling average window & minimum pattern length
SAV_DYNAMIC_HYSTERESIS=5             # Initial exit threshold offset (auto-tuned)
SAV_DYNAMIC_MIN_DELAY=3              # Initial min seconds between threshold switches (auto-tuned)
SAV_DYNAMIC_SWITCH_DELTA=4           # Initial min score delta for threshold switches (auto-tuned)
SAV_DYNAMIC_THRESHOLD_OFFSET=13      # Initial adaptive threshold offset
PSD_CHARGE_FULL_INTERVAL=30          # Charge cycles between 100% battery calibration charges

# Pattern Recognition Constants (implementation values, not configuration variables)
PATTERN_SIMILARITY_STRONG=90         # >= 90% similarity = match / promotion / merge
PATTERN_SIMILARITY_CLEANUP=70        # >= 70% similarity = prune redundant candidates on startup
PATTERN_HITS_MINIMUM=2               # >= 2 occurrences required for proactive switching
PATTERN_SAMPLE_COUNT=10              # Normalized pattern length (10 samples)
PATTERN_SIMILARITY_TOLERANCE=3       # +/- 3 score tolerance per sample
MAX_PATTERNS_PER_PROFILE=20          # Maximum permanent patterns retained per profile
```