# Notes for Tom (and Tom's AI) — `feat/garmin-overnight`

This document summarizes what our fork (`oskarrrrrrrrrr/openwhoop-garmin` + `oskarrrrrrrrrr/analytics-garmin`, branch `feat/garmin-overnight`) adds on top of upstream, how WHOOP and Garmin coexist in one app, what we adopted from your recent commits, and which fixes/features are clean cherry-pick candidates for `Tomadm21/openwhoop` and `Tomadm21/analytics`.

---

## 1. One App for Both WHOOP and Garmin

You do **not** need separate apps for WHOOP and Garmin:
- **WHOOP remains the default** and all 6 WHOOP freeze goldens (`test/whoop_freeze_golden_test.dart` in `UTC`, `Asia/Kolkata`, and `America/New_York`) plus `test/two_device_fixture_test.dart` pass byte-for-byte on `kAlgoVersion = 147`.
- **Garmin is a clean opt-in device mode** (Profile → Devices / Garmin Connect):
  - Live Garmin Connect sync, GDPR-ZIP import, and BLE Garmin watch pairing.
  - Garmin-specific UI adjustments (such as folding the redundant band overview into Today and showing the compact Körper-Check card) only activate in Garmin mode; WHOOP mode stays intact.

---

## 2. What We Adopted from Your Recent Commits

From `Tomadm21/analytics`:
- **`pulshain/night-quality-v142` (`8f51953`)** → adopted `lib/src/onehz/sleep/hr_fallback.dart` + `test/onehz/hr_fallback_test.dart` (gap-bounded, measured-sample rolling median and off-by-one duration fix in `hrLedSleepWindow`).
- **`edge-estimates` (`5073bfb`)** → adopted `lib/src/onehz/clinical/load_trimp.dart` (`bankDailyLoad` + optional `minuteKeys` for sustained daily pulse rises above a sitting baseline).
- Both landed in `analytics-garmin` at **`3d04a9a`**.

From `Tomadm21/openwhoop`:
- **`main` (`55ba7cc`, PR #9)** → adopted exclusive sleep `offsetSec` in `lib/compute/derivation_engine.dart` and `lib/compute/derive_prepare.dart`, the `keepsBankedNight` rule letting a later motion-led `auto` night supersede an overlapping provisional `auto_fallback` HR dip when intact 1 Hz history is present, and `test/late_sleep_selection_test.dart`.
- Landed in `openwhoop-garmin` at **`0cbfc7c`** (with `kAlgoVersion = 147` and updated v147 freeze goldens).

---

## 3. Improvements & Bug Fixes Worth Cherry-Picking

### A. In `analytics-garmin` (`feat/garmin-overnight`)

| Commit | Summary | Why it's worth taking | Conflict risk |
|---|---|---|---|
| **`2081803`** / **`c424c05`** (`8e414d9`) | `rsaRespRate`: withhold aliases under coupled breathing (heart-rate coupling limit + test corpora) | Prevents false respiratory-rate readings when breathing frequency aliases with low HR / beat-to-beat coupling. Pure 1 Hz clinical improvement, benefits WHOOP and Garmin alike. | Low (`lib/src/onehz/clinical/rsa_resp_rate.dart` + tests) |
| **`6958198`** (`231b89a`) | Review fixes L1, L4, L5: host-independent local timestamps, SRI open evenings without a next night, nocturnal-only SpO2 | Eliminates host-timezone drift in local timestamp parsing and fixes two edge cases in SRI and SpO2 aggregation. | Low |
| **`c79b3c6`**, **`b783741`** (`1e0b2cd`, `aa509dd`, `e8e2cd2`) | **Körper-Check** (multi-signal overnight illness/strain warning) | Combines overnight HRV, RHR, skin temp, resp rate, and training-load confounder into a green/yellow/red check with false-alarm feedback and `loneStrongZ = 4.5`. | Low (mostly additive) |
| **`8de4d85`** (`97a7c3c`, `77e239a`) | Garmin GDPR-ZIP parser & anonymized coach-history export fixes | Only needed if you adopt Garmin GDPR import / coach export. | Additive |

### B. In `openwhoop-garmin` (`feat/garmin-overnight`)

| Commit | Summary | Why it's worth taking | Conflict risk |
|---|---|---|---|
| **`5f1a9fd`** | `fix(guides)`: scope alarm guide's weekday labels to the `Weekly schedule` group | Real UI bug fix: previously, weekday labels ("Tue"/"Di") on the Sleep page could match the weekly calendar instead of the alarm schedule. Includes regression test. | Very low |
| **`382168f`** | `fix(skeleton)`: placeholder bars on a gradient `Surface` (`P.panel`) take the card's tone, not the scaffold's | Real dark-mode/gradient visual fix: `placeholderSurfaceOf` evaluates the card's gradient at the row instead of falling back to the scaffold background. Includes dark-mode test. | Very low |
| **`c4b9b97`** (`6e7bca2`) + **`8d9ce17`** | Today week-strip day navigation, shared page edge margins, compact diagnostics banner | Lets users swipe/tap days directly from the Today header week strip, unifies horizontal page margins, and backs up display toggles cleanly. | Medium (UI files) |
| **`4a670a1`** + **`8d9ce17`** | Compact, expandable Körper-Check card on Today | Clean single-line collapsed summary showing only deviating chips; expands on tap. | Low–Medium (Today screen) |
| **`10f091b`** | App review P1/P2 fixes (WHOOP-mode isolation, backup table coverage, etc.) | Hardens WHOOP/Garmin mode separation and backup persistence. | Medium |

---

## 4. What We Intentionally Kept Separate

- **Pulshain / Taktlio / Tempo branding & website** (`e3dbf2a`..`6a13bb7`, `57d6398`): kept separate so branding stays independent.
- **`wrist_activity.dart` (`5073bfb`)**: we don't carry the synthetic `edge_*` estimators.
- **PR #7 test fixes (`7591819`)**: we already resolved our red tests in `ps/red-tests` (`ea3803b`), including the two real app bugs (`5f1a9fd`, `382168f`).
- **PR #8 (`072f751`, TCX import / weekly step share / web demo)**: nice features, deferred for now to keep this release focused on Garmin + sleep stability.
