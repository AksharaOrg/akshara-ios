# Keyboard presentation crash: missing document identifier

Investigated 8 December 2026 from `AksharaKeyboard-2026-12-08-145544.ips`.
The original report is not stored in this repository.

## Evidence

- TestFlight 0.1.0, build 45, iOS 27.3 (24C65).
- Main-thread `EXC_BREAKPOINT` / `SIGTRAP` in
  `UUID._unconditionallyBridgeFromObjectiveC(_:)`; not a jetsam termination.
- The extension launched at 14:53:23.9359 +0530 and crashed at
  14:55:43.6544 +0530, about 140 seconds later. This is a presentation in an
  existing extension process, not evidence of a process-startup failure.
- The app image UUID is `53E6EDE3-DF20-3025-9788-E42D47882F51`.
  The matching 11 October archive's dSYM resolves app offsets 246888, 319480,
  and 60388 to `requestClipboardCapture()`, the deferred closure in
  `viewDidAppear(_:)`, and its dispatch thunk, respectively.

## Cause and fix

Clipboard History starts deferred capture just after presentation. Its direct
read of `textDocumentProxy.documentIdentifier` can encounter a nil Objective-C
NSUUID while UIKit has no attached document. Swift exposes this property as a
required UUID, so that read traps before any pasteboard capture occurs.

The controller already had a nil-safe KVC accessor for composition and Delete,
but clipboard capture and some Sinhala correction/phonetic-choice paths still
used direct reads. All remaining direct reads now use the safe accessor.
Clipboard capture skips an unidentified session and retries through its
existing timer. Deferred clipboard and correction results require the same
non-nil document identifier. New corrections/phonetic choices are skipped
until identity is available; normal typing and word commits remain available.

This crash is consistent with the system keyboard appearing instead of Akshara.
The report alone does not prove that every reported extra Sinhala keyboard
entry has this cause.

## Validation

- Optimized prediction/composition regression suite passes, including a proxy
  fixture whose Objective-C NSUUID is nil, becomes valid, disappears, and then
  identifies a different field.
- Release simulator build of the app and extension succeeds.
- Source audit finds no direct `.documentIdentifier` property reads remaining
  in the extension.
- Physical-device confirmation on the affected iOS version remains pending.
  With Clipboard History on, repeatedly open new ordinary text fields, switch
  apps and keyboards, and type immediately after presentation. Repeat with
  Clipboard History off, and verify capture resumes once a document is attached.
  Check Analytics Data for a recurrence of this crash signature.

The fix is local; it has not been uploaded to TestFlight or the App Store.
