# Measurement protocol

Use a clean checkout and a package embedding its source SHA. Keep the canvas foreground during a timing run. Stop or interruption outcomes remain in the evidence tree. Demo runs switch focus deliberately to a separate window with a decoy button.

| Profile | Workload | Claims |
| --- | --- | --- |
| demo | Click and drag, right double click, two focus changes, stop while held, modal while held, controller kill, resize while held, readiness timeout and readiness release | Exact replay and fail-closed transitions |
| pixel | Bounded macOS swatch timeout and release | Zero pointer events on timeout and two after the matching sampled color |
| pilot | 600 pulses at 72 ms intervals | Timing and acknowledgments over about 43 seconds |
| full | 50,000 pulses at 72 ms intervals | 100,000 canvas receipts and one hour of run time |

```sh
make demo EVIDENCE=.evidence/demo-01
make negative EVIDENCE=.evidence/demo-01
make acceptance PROFILE=pilot EVIDENCE=.evidence/pilot-01
make acceptance PROFILE=full EVIDENCE=.evidence/full-01
make verify EVIDENCE=.evidence/full-01
make acceptance PROFILE=pixel EVIDENCE=.evidence/pixel-01
make negative EVIDENCE=.evidence/pixel-01
make scheduler-bench
```

The expected emergency stop target is 100 ms from the canvas Stop action through controller termination and the actual delivered cleanup event. The test calls the same Stop action used by the canvas control, using a fixture command. Crash cleanup has a separate 850 ms bound. The hard gate requires the controller to die while the canvas owns a button.

The verifier computes request lateness, request-to-canvas latency, deadline-to-canvas latency, interarrival error and first-to-last drift. Reports use nearest-rank p50, p95, p99 and max in milliseconds. Hardware and toolchain accompany the raw evidence. CPU usage comes from child-process accounting and includes measurement subprocess overhead. Whole-machine battery telemetry samples voltage and current when available. A power adapter or unsupported hardware can make the samples unsuitable for estimating app power. Battery samples never serve as an isolated app-energy claim.

`make scheduler-bench` runs offline fake-clock replay through a release executable. It reports raw warmup and five samples for one fixed workload. Its times include process startup and parsing. They are offline computation figures.
