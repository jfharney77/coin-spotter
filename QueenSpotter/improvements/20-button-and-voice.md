# 20. Capture button and voice commands

Area: hands-free. Size: M. Needs: the glasses. Spends: nothing.

## Why

The only control is the automatic gate. When it will not open (odd light, a frame held close) the wearer cannot force a scan; when it opens on the wrong thing they cannot stop it; when they miss what was said they cannot hear it again. Their hands are gloved and full, and the phone is out of reach. The SDK offers the glasses' capture button and on-device speech transcription, both marked experimental.

## What changes

1. Read the interfaces first. The `.swiftinterface` files of `MWDATInputs` and `MWDATSpeech` in the pinned SDK decide what is possible; nothing below is to be written from memory. If either module is missing from 1.0.1, the SDK pin moves to 1.1.0 and CoinSpotter is left on its own pin.
2. Capture button:
   - one press: scan now, skipping the gate's wait but not the photo quality check;
   - press during a scan: cancel it, "Cancelled";
   - double press, if the SDK reports it: repeat the last verdict.
3. Voice commands, matched as whole words from the on-device transcript, with a short list of spoken forms each:

   | Command | Does |
   |---|---|
   | "scan", "look", "check" | scan now |
   | "again", "repeat" | repeat the last verdict |
   | "where" | repeat only the position (live, if spec 10 is following) |
   | "next frame" | start a new scene and count the frame (spec 22) |
   | "quiet" / "talk" | coaching off / on; verdicts are always spoken |
   | "stop" | end the session |

4. A command parser in Core: transcript text in, command out, with a guard against the app hearing itself. Listening is paused while the Announcer speaks and for 300 ms after.
5. A short confirming sound for each accepted command, distinct from the capture tick.
6. Settings: voice commands on or off, button on or off, and a live test line showing what was heard.

## Where

`Core/Sources/QueenCore/Commands.swift` (new: parser and command enum), `ScanScheduler.swift` (manual trigger, cancel, quiet mode), `App/Controls.swift` (new: the two SDK modules), `App/Announcer.swift` (speaking state, confirm sound), `App/SpotterModel.swift`, `SettingsView.swift`, `project.yml` (speech and microphone usage descriptions if required).

## Done when

- Parser tests: each spoken form, the same words inside a longer sentence ("I'll check again later" must not fire two commands), and text arriving while the app is speaking is ignored.
- Scheduler tests for manual scan, cancel and quiet mode on the simulated clock.
- On the device: each command works with the veil on, beside an open hive or a recording of one, 9 times in 10.

## Risks

- Hive noise and a veil over the microphones may defeat recognition. The button is the dependable half; build it first.
- Words like "stop" and "check" occur in ordinary talk to a helper. Consider a required lead word ("spotter, scan") if false triggers show up in the first field session.
