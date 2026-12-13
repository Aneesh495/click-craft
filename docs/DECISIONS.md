# Architecture decisions

## 01. One portable domain core

The native editor and offline CLI use CraftCore. A preview and a live run expand the same source with the same limits. The Python oracle is separate to make verification sensitive to planner errors. [Planner](../Sources/CraftCore/Planner.swift).

## 02. Versioned data instead of scripts

Recipes describe a bounded graph with typed values. The parser can migrate flat version 1 files without executing arbitrary code. The schema has explicit fields so users can inspect what import accepts. [Recipe parser](../Sources/CraftCore/Recipe.swift).

## 03. Normalize anchors to a known view

A portable point is relative to the canvas view. Screen origins and per-display scale are acquired on the host. Layout changes make a live binding stale. [Geometry](../Sources/CraftCore/Geometry.swift).

## 04. Use absolute monotonic deadlines

A tick computes the nominal time from the start and the accumulated conditional delay. Each delivery has a minimum wall gap and a maximum allowed dispatch lateness. Absolute timing avoids compounding sleep calls. [Runner](../Sources/CraftCore/Runner.swift).

## 05. Ship passive pointer-only actions

Each input kind is explicitly represented. The canvas accepts input over an inert surface and separate controls remain outside recipe routing. The app uses registered shortcuts for operator controls. [Canvas](../Sources/CraftDesktop/Canvas.swift).

## 06. Use process-targeted Quartz

PID targeting keeps marked events within the separate receiver process when focus changes between guard and post. The receiver consumes marked events before dispatch to general AppKit controls. [Quartz adapter](../Sources/CraftDesktop/QuartzSink.swift).

## 07. Bind a live run to a generation

Focus loss, modal display, view movement and changed display topology invalidate the generation. Each restart allocates a new session and demonstrates new operator intent. [Live run](../Sources/CraftDesktop/LiveRun.swift).

## 08. Retain one pointer owner

Planner and runtime track one pressed button and enforce a maximum hold duration. Explicit cleanup is limited to the same foreground receiver. The canvas holds independent state. [Runner](../Sources/CraftCore/Runner.swift).

## 09. Require one observed acknowledgment per request

A one-element window prevents a busy receiver from accumulating input. The child writes its observed trace before acknowledging. OS replay of the last observed event is counted and suppressed. [Quartz adapter](../Sources/CraftDesktop/QuartzSink.swift).

## 10. Let the canvas recover from controller death

The canvas tracks an expiring monotonic lease. A lost controller can leave evidence in the receiver while its locally owned press is cleared. This recovery is scoped to the inert canvas. [Canvas watchdog](../Sources/CraftDesktop/Canvas.swift).

## 11. Separate profile storage from run evidence

Profile saves use atomic replacement. Session directories are created exclusively and contain copied recipe bytes. Bounded trace writers retain both perspectives from a live run. [Profiles](../Sources/CraftDesktop/Profiles.swift), [session storage](../Sources/CraftDesktop/Session.swift).

## 12. Publish verifiable previews

Hosted builds stage exact tag artifacts. Published digests and independent fixture replay distinguish install verification from desktop capability. Incomplete platform gates stay visible. [Release workflow](../.github/workflows/release.yml), [verifier](../tools/verify.py).
