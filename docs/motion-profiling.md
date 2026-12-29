# EVyahe physical-device motion checks

Use the same revision, data mode and sequence on a physical iPhone and Android phone. The [Flutter profiling guide](https://docs.flutter.dev/perf/ui-performance) explains why device measurements need profile mode. The normal app does not load this recorder.

## Start a run

1. Connect an unlocked phone and check that Flutter lists it as a physical device. Android needs authorized USB debugging. iOS needs trust, Developer Mode and an available signing identity for Runner.
2. In the project root, replace `DEVICE_ID` with the identifier from the first command.

```sh
flutter devices
flutter run --no-pub --profile -d DEVICE_ID -t tool/profile_motion.dart
```

3. Start with the sample member account and the schematic map for repeatable comparisons. For a separate native map run, append `--dart-define-from-file=mapbox.json` using the existing configuration. Confirm that tiles actually appear. Keep schematic and native results separate.
4. Record model, OS, app revision, reported refresh rate, power mode, data mode, map type and motion setting. Allow the device to cool between runs. Keep the first run separate from three warm repetitions.

## Exercise each workflow

Wait for an `EVYAHE_MOTION` line after each interaction group before starting the next. Match the sample numbers to the actions in your notes. Repeat with the device's reduced-motion setting enabled. Check that taps still work, values update immediately and canceled actions stay canceled.

| Workflow | Repeatable actions | Check visually |
|---|---|---|
| Launch and onboarding | Launch, swipe forward, reverse halfway, then select Skip | Bolt stays fixed, indicator follows the swipe, sign-in is immediately available |
| Navigation | Cycle Home, Community, Route, Services, Profile and Home twice, including rapid reversals | Selected tab, touch response, saved scroll position and glass bar |
| News | Switch regions three times, fling through stories, open one and go back | Correct article, image transition and scroll restoration |
| Members | Open a large roster, scroll down and back, switch tabs | Record roster size, look for stalls, missing rows or repeated entrances |
| Map and route | Select a route, change alternatives, interrupt a camera movement with a pan, recenter, then start and end a simulated trip | Map follows the gesture, panel and labels stay in sync |
| Controls and overlays | Drag battery and cost sliders, open and dismiss sheets several times | Values track the finger and touch targets remain usable |
| Platform navigation | Cancel and finish an iOS edge swipe or use Android system Back during a transition | No blank frame, stuck overlay or duplicate destination |

If a workflow is unavailable in the chosen data mode, mark it untested. Avoid changing live records to create fixtures.

## Interpret the output

The recorder logs one JSON summary after two seconds without frame reports. It also splits samples at long frame gaps, reported refresh-rate changes, app hiding and 3,600 frames. A continuous animation may span multiple summaries. Each line covers rendered Flutter frames, so a static screen may produce no line.

- `firstFrame`, `lastFrame` and `frames` identify the sample. Check the frame count before interpreting high percentiles.
- `buildUs`, `rasterUs` and `spanUs` give median, p95, p99 and maximum times in microseconds. Divide by 1,000 for milliseconds. Span runs from vsync to raster completion.
- `budgetUs` is one refresh interval, about 16.67 ms at 60 Hz or 8.33 ms at 120 Hz. The recorder compares unrounded intervals. If Flutter reports no valid rate, the budget and counts are omitted.
- `buildOver` and `rasterOver` flag slow stages. Divide `eitherOver` by `frames` for the fraction exceeding either budget. A frame slow in both stages counts once. For combined samples at one rate, sum the counts and frame totals separately. Keep percentiles per sample.

These [Flutter timing signals](https://api.flutter.dev/flutter/scheduler/SchedulerBinding/addTimingsCallback.html) help locate expensive work. They cannot establish exact displayed FPS, dropped presentations, touch latency, native splash duration or native Mapbox smoothness. Adaptive refresh rates can vary during a batch. For a repeatable hitch, inspect the matching frames in Flutter DevTools and compare with a run using the normal `lib/main.dart` target. Check native map presentation separately on each phone.

| Phone and OS | Hz | Scenario and run | Motion setting | Sample IDs | Frames | Build p95 ms | Raster p95 ms | Either over budget | Observed behavior |
|---|---|---|---|---|---:|---:|---:|---:|---|
| iOS | | | | | | | | | Awaiting hardware |
| Android | | | | | | | | | Awaiting hardware |

## Live navigation field checks

Run the repeatable checks first with `flutter test --no-pub test/gps_reliability_test.dart --name 'live drive replay'`. They use generated positions, a virtual clock, fixture Directions replies and simulated platform channels. They cover a 30-minute route, traffic loss and recovery, lock and unlock, a missed turn, a signal gap and arrival. They cannot establish actual GPS accuracy, audio output, power use or native background behavior.

Use a physical iPhone and Android phone with the same revision, the normal app entry point, the existing [Mapbox configuration](mapbox-setup.md) and a signed-in test account. Confirm a fresh position, road geometry and **Start Navigation** before recording a live run. Keep sample mode and **Simulate drive** results separate. Set up while parked. A passenger can record observations and operate the phone. Observe naturally occurring detours and signal loss without creating hazardous conditions.

| Scenario | Evidence to record |
|---|---|
| Departure and turns | Time to first reliable fix, whether the marker follows the correct road, missed or repeated instructions, camera behavior at a stop and after resuming |
| Route changes | Whether old prompts stop after leaving the route, replacement starts at the latest fix, battery and destination carry over, ETA recovers after a connection gap |
| Screen locked | Location continuity, current lock-screen cue, audible prompts, stale cue removal during a signal gap, recovery without duplicate announcements |
| Audio interruption | While parked, check a call and audio output change. Record any replay of a stale maneuver, lost speech or music that fails to resume. |
| EV stop | Compare estimated and indicated charge while parked. Check skip or confirmed departure and verify that a resolved stop stays excluded. Mark unavailable scenarios untested. |
| Arrival or End route | One arrival announcement when applicable, removal of the driving display, no further guidance and no active navigation service |

Record revision, model, OS, elapsed minutes, power mode, battery percentage before and after, charging state, heat warnings and unexpected pauses. Keep precise tracks, account identifiers and credentials out of reports. Mark each scenario passed, failed or untested separately for each phone.

| Platform | Field run status |
|---|---|
| iOS | Pending physical validation |
| Android | Pending physical validation |
