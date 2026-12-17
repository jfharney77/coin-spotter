# 21. Hive profiles

Area: app. Size: S. Needs: nothing. Spends: nothing.

## Why

Settings has one "queen marked, which colour" choice for everything. A beekeeper with four hives has four queens: one marked green, one blue, one unmarked, one unknown after a swarm. The marking colour is the best filter DotFinder has, and the default "any colour" is where most of its false positives come from. Changing it between hives means taking the phone out of the suit.

## What changes

1. A profile per hive: name, queen marked (yes, no, unknown), mark colour, queen's year, clipped wing (yes or no), and a free note. Stored as one small JSON file.
2. Year to colour, both ways, using the international code: years ending 1 or 6 white, 2 or 7 yellow, 3 or 8 red, 4 or 9 green, 5 or 0 blue. Entering the year fills the colour; the colour can still be overridden, since not everyone follows the code.
3. The active profile feeds the pipeline:
   - DotFinder looks only for that colour, or for nothing at all when the queen is unmarked (so glare and pollen cannot raise a false "marked queen");
   - the locate and verify prompts get one added sentence: "This colony's queen is marked with a green dot" or "is not marked", or nothing when unknown;
   - a clipped wing is mentioned to pass 2 as one more cue.
4. Choosing the hive without hands: at session start the app says "Which hive?" when voice is on (spec 20) and accepts a profile name or number. Without voice, the last used profile is kept and its name is spoken at start, "Hive three, green", so a wrong one is noticed.
5. After a confident sighting that disagrees with the profile (a clear blue dot in a hive recorded as unmarked), the app says so once and History offers to update the profile. It never changes one by itself.
6. Each scan record carries the profile name, which the inspection log (spec 22) and field export (spec 05) use.

## Where

`Core/Sources/QueenCore/HiveProfile.swift` (new: the struct, year and colour mapping), `DotFinder.swift` (already takes one `MarkColour`, including `.any`; the pipeline skips it when the queen is unmarked), `Prompts.swift` (the optional sentence), `App/ProfileStore.swift` (new), `App/ScanPipeline.swift` (`ScanSettings.profile`), `App/Views/ProfilesView.swift` (new), `SettingsView.swift`.

## Done when

- Tests: year to colour for all ten digits; a profile of "unmarked" makes DotFinder return nothing on an image with a drawn dot; the prompt sentence appears and disappears as it should, and the unknown case leaves the prompt identical to today's.
- The old single setting is migrated into a first profile named "My hive".

## Risks

- Telling the model "the queen is green" could make it see green. The sentence states a fact about the colony and asks for nothing; spec 03's rehearsal should include a few tiles with the wrong colour stated to check it does not invent a mark.
- A wrong active profile silently disables dot finding. Speaking the profile at start is the guard.
