# 10. Follow the queen in the stream

Area: pipeline. Size: L. Needs: the glasses, and 09 helps. Spends: nothing.

## Why

The answer arrives 4 to 12 seconds after the photo. By then the wearer has moved their head and the queen has walked. "Upper right" describes where she was. A marked queen could be followed in the video for free, since DotFinder already sees her dot at two frames a second.

## What changes

1. After a verdict of marked, likely or possible, the pipeline enters a `following` state for up to 30 seconds.
2. Marked queens: DotFinder's detections are matched frame to frame by nearest neighbour within `dotMatchDistance`. While the dot is held, the position is live.
3. Unmarked queens cannot be seen in the stream, so the scene is followed instead: the photo is matched to each stream frame by a coarse shift estimate (block matching on 320 pixel copies), and her photo position is carried through that shift. This corrects for head movement, not for her walking, and it says so by widening what it claims: after 10 seconds an unmarked position is spoken as a region, not a spot.
4. Speech while following, sparing by design:
   - when the position crosses into another grid cell: "Now centre left."
   - when she leaves the view: "Out of view, to your right."
   - when she is within the middle cell for 2 seconds: "In front of you."
   - never more than one update every 3 seconds.
5. "Where?" (spec 20) or the capture button repeats the current position on demand.
6. Following ends on a new scene (gate closes and reopens), on loss for 5 seconds, or at 30 seconds, silently.

## Where

`Core/Sources/QueenCore/Tracker.swift` (new: dot association, shift estimate, state machine with injected clock), `ScanScheduler.swift` (new state), `Phrases.swift`, `App/ScanPipeline.swift` (`analyze`).

## Done when

- Tests with synthetic frame sequences: a dot moving 10 pixels a frame is held; a second dot appearing far away does not steal the track; a scene shifted by known amounts is tracked within 8 pixels at stream scale.
- A simulated-clock test covers the speech limits above.
- On the device with a painted target on a printed frame: turning the head slowly, the spoken cell matches what the wearer sees in at least 9 of 10 tries.

## Risks

- Photos may pause the stream (unmeasured). If the stream returns a second or more after capture, the shift estimate must start from a large search window.
- Two frames a second is slow for tracking. Raising the analysis rate while following costs battery; try 4 a second for the 30 seconds only.
- More talking is not always better. The update lines must be easy to switch off in Settings.
