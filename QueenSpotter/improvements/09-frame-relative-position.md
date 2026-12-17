# 09. Position relative to the frame

Area: pipeline. Size: M. Needs: nothing. Spends: nothing.

## Why

"Upper right" is spoken relative to the photo. The wearer holds a wooden frame, often tilted, sometimes filling half the picture. If the frame sits in the lower left of the photo, "upper right of the photo" may be the frame's top bar or empty air. What the wearer wants is "top bar end, right side".

## What changes

1. A pure function `FrameFinder.find(in: PixelImage) -> Quad?` that looks for the frame's wooden bars: long, straight, pale, low-texture bands that bound the comb region SceneGate's colour test already marks. It returns the four corners of the comb area, or nil when fewer than three sides are found.
2. Method, kept simple: downscale to 320 pixels, take the comb mask, find its largest connected region, fit a four-sided outline to its border, and accept it only if at least three sides are straight within tolerance and the region covers 25 to 95 percent of the picture.
3. When a quad is found, candidate positions are mapped through it to a unit square before the 3 x 3 grid is applied, so the grid is the frame's grid, whatever the tilt.
4. Phrases change with it: "Queen, likely. Top right of the frame." and, near a bar, "by the top bar" or "by the left side bar" in place of "near the edge". When no quad is found the wording stays as today, relative to the view.
5. The top bar is told from the bottom bar by thickness (it is the thicker one, with lugs). If that is unclear, assume the frame is upright as held.
6. History draws the quad on the photo so wrong fits are easy to spot.

## Where

`Core/Sources/QueenCore/FrameFinder.swift` (new), `Geometry.swift` (quad to unit square mapping), `Phrases.swift`, `Types.swift` (optional `frameQuad` on `ScanResult`), `App/ScanPipeline.swift`, `ScanPhotoView.swift`.

## Done when

- Tests on synthetic frames: a comb rectangle with pale bars, rotated 0, 15 and 30 degrees and shifted off centre, is found within 3 percent of its true corners; a photo filled edge to edge with comb returns nil.
- A candidate at a known frame position is spoken with the same grid cell at every rotation.
- On the whole-frame images in the evaluation set, a table of found, not found and wrong (checked by eye from overlays).

## Risks

- Bars are often dark with propolis, hidden by fingers, or covered in bees. Returning nil must be common and harmless.
- A plain rectangle fit ignores perspective. At the angles people hold frames, the error is smaller than one grid cell; a full homography is not worth it yet.
