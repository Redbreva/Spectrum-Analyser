# Spectrum Analyser

A graphic equaliser and spectrum analyser for the Mac. It listens to the sound any app is playing (or
all of them at once), shows it as it happens, and lets you reshape it before it reaches your speakers.

![The main window](docs/bars.png)

*The pictures here use music made up by the app itself.*

Needs a Mac with Apple silicon and macOS 14.4 or later. There is no virtual sound card or driver to
install, and no third-party code.

## Installing

1. Open the downloaded `.dmg` and drag **Spectrum Analyser** onto Applications (or unpack the `.zip` and
   move the app there yourself).
2. Open it. The app is not notarised by Apple, so the first time macOS will refuse. Go to System Settings ›
   Privacy & Security, scroll down and choose **Open Anyway**. On macOS 14 you can instead right-click the
   app and choose **Open**.

## Using it

1. Open the app. The first time, macOS asks whether it may record system audio: choose **Allow**. Sound
   is analysed as it passes through; nothing is recorded or sent anywhere.
2. Play some music. **All apps** listens to everything; the menu beside the power button picks one app
   and leaves the others alone.
3. Move the sliders. Each one sits directly under the part of the spectrum it changes.

| To do this | Do this |
|---|---|
| Change one band | Drag its slider |
| Draw a shape across several | Hold Shift and drag across them |
| Return a slider to 0 | Double-click it |
| Return them all to 0 | **Flat**, or ⌘0 |
| Compare with the unequalised sound | The **Equaliser** switch, or ⌘B |
| Take out the vocals, or hear only them | The **Vocals** slider: left takes them out, right leaves only them. Double-click for normal |
| Do that to the picture but not the sound | The speaker button beside **Vocals**; it turns into an eye |
| Change the view | ⌘1 Bars, ⌘2 Curve, ⌘3 Waterfall, ⌘4 VU Meters |
| Fill the screen with just the spectrum | The arrows button at the right of the top bar, or ⇧⌘F; the same again, or Esc, to go back |
| See left and right separately | **Reflect Left and Right** under the sliders button, or ⇧⌘R (bars and curve) |
| Show where the notes are | The piano button in the top bar, or ⇧⌘N |
| Read a frequency, note and level | Point at the spectrum |
| Leave the Mac's sound alone | The power button, or ⇧⌘P |

The coloured **bars** are the sound you hear, the **grey** line is the sound as it arrived, and the
**amber** sliders are your settings. The amber line is the equaliser's true combined response: what it
actually does to the sound.

- **Colours**: eight schemes, shared by the bars, curve and waterfall, from the button showing the current colours or
  View › Colours. Most colour by loudness: the top colour goes to the loudest parts of the music at the
  time, and on the level meters it means close to full scale. Rainbow colours by pitch.
- **Waterfall** shows the last 12 seconds, in the same colours: dark for quiet, bright for loud. Time runs
  left to right with low notes at the bottom, so a drum beat is an upright stripe and a held note is a level
  line, with fainter lines above it for its overtones. Solo instruments and voices give the clearest picture;
  a loud, full band fills it. The colours follow the loudest sound of the last few seconds, and high
  frequencies are lifted a little (1.5 dB per octave), so read levels from the bars, not from here. To have
  time run downwards, with frequencies in line with the sliders, use the sliders button in the top bar or
  View › Waterfall Direction.
- **Curve** shows the finest detail, in the same colours, with the last four seconds drifting away
  behind it. Each note stays above its own frequency, so a held note makes a ridge and a beat makes a row of
  hills. Read levels from the bright curve at the front: the ones behind are raised to look further away. For
  the front curve alone, turn off **Show Trail**, under the sliders button in the top bar.
- **VU Meters** shows two needles instead of a spectrum: the left and right level of the sound you hear. They
  move like the real thing, following the average level rather than the peaks and taking 0.3 seconds to get
  there. The orange needle marks the highest level lately, **Current** and **Max.** give both as figures in dB,
  and the **OL** lamp lights when the sound reaches full scale. Under the sliders button in the top bar you can
  choose which level reads 0 VU. **Automatic** sets it from the loudest parts of what is playing, so quiet and
  loud music both use the whole dial; the level it has chosen is shown at the top of each meter. The colours
  button offers Lime, Amber, Ivory, Ice Blue and Night.
- **Reflect Left and Right** splits the bars or the curve along a line across the middle: the left channel goes
  up from it and the right channel goes down, each with its own dB scale. Turn it on under the sliders button
  in the top bar, or with ⇧⌘R. It works in full screen too. The separate L and R level meters are left out.
- **Peak hold**: the short lines left above the bars and meters at recent peaks, and the faint line above the
  curve when neither the trail nor the original is showing. Turn them off with **Show Peak Hold**, under the
  sliders button in the top bar. Full screen never shows them,
  except for the orange needles on the VU meters.
- **Full screen spectrum** shows the bars, curve, waterfall or meters and nothing else, right to the edges (with the
  piano keys along the bottom or right if the notes are switched on).
  Bars and curve are stretched so that the loudest come close to the top. The equaliser carries on working.
  Move the mouse to bring back the top bar; it hides again after a few seconds. The Mac stays awake
  and the screen saver stays off until you leave full screen, even when the music is paused.
- **Notes**: the piano button in the top bar (or ⇧⌘N) puts a piano keyboard along the frequency scale of the
  bars, curve or waterfall (up the right-hand side, beside the newest sound, when the waterfall runs left to right), in full
  screen too, tuned to equal temperament with A4 at 440 Hz. The octaves are numbered so that
  middle C is C4, and the A4 key is orange. Pale stripes mark the white keys where there is room, and a line
  marks the start of each octave. Keys beyond the 88 of a real piano are dim. With the finest bars, each bar
  is then exactly one note. It shows the pitches in the sound, not which keys were pressed: most instruments
  add overtones higher up, and the lowest notes are so close together that they spread over several bars.
- **Vocals** uses the voice isolation built into macOS, on your Mac. It is made for voices in general, so
  expect some leftovers, and expect harmonies, heavy echo and voice-like instruments to confuse it at times.
  While in use it delays the sound by about another eighth of a second: fine for music, but lips on video will
  be out of step. At **Normal** the sound does not go through it at all.
  To watch the vocals while hearing the whole song, click the speaker button beside **Vocals** so that it
  becomes an eye. The sound is then left alone, with no extra delay, and only the picture and the level meters
  change, about an eighth of a second behind the sound.
- **Auto Level** listens to the result and turns it down only if your settings would push it over full
  scale, and only as far as needed. Boost a band the music hardly uses and nothing else gets quieter.
  It shows how much it is taking off, and eases back slowly when it is no longer needed. With it off, a
  limiter holds back any peaks over full scale and says so.
- **Sliders blend with their neighbours.** A raised slider also lifts the bands beside it, by half as
  much next door and fading out after that. A slider at 0 adds nothing of its own, so the sound carries
  straight across it between two raised ones. To make a dip there, pull it below 0.
- **10 or 31 bands**: an octave each, or a third of one. Changing over keeps the shape.
- **Presets**: 14 built in, and you can save your own.
- Closing the window quits the app and puts the original sound back. Minimise it to keep equalising.

![The eight colour schemes](docs/colours.png)

![The spectrum full screen](docs/fullscreen.png)

![Curve view with 31 bands](docs/curve.png)

![Curve view with left and right reflected](docs/reflected.png)

![Waterfall view](docs/waterfall.png)

![The waterfall full screen with the notes showing](docs/notes.png)

![VU meters](docs/meters.png)

## Good to know

- The sound is delayed by about 23 ms at 48 kHz, which is too little to notice with video. It is more while
  **Vocals** is changing the sound.
- It follows the output chosen in System Settings › Sound, including when you plug in headphones.
  Multi-Output and Aggregate devices are not supported.
- Some apps may protect their sound from being shared; those would show as silence.
- If nothing arrives, look in System Settings › Privacy & Security › Screen & System Audio Recording,
  under **System Audio Recording Only**. Without permission the app never mutes anything, so your sound
  carries on as normal.

## Building

```
./bundle_app.sh         # builds the app
./run_tests.sh          # runs the tests
./make_readme_pdf.sh    # makes this page into a PDF (needs pandoc and Google Chrome)
./package_release.sh    # makes the release .dmg and .zip (app and PDF)
```

Everything is built in `~/Developer/Builds/Spectrum-Analyser`, never in this folder.
`SPECTRUM_BUILD_DIR` changes that.

| Folder | What is in it |
|---|---|
| `Sources/CAudioEngine` | The real-time sound path, in C: vocals, filters, limiter, Core Audio callback |
| `Sources/SpectrumCore` | Equaliser maths, presets and frequency analysis |
| `Sources/SpectrumAnalyserApp` | The connection to other apps' sound, the window, and the Metal drawing |
| `Tests` | Checks that what comes out matches what is drawn |

The app is signed locally, not with an Apple developer certificate. Its signature names it by identifier
so that macOS remembers the sound permission between builds.

`LaunchOptions.swift` lists the command-line switches for making the pictures above and for measuring
live sound.
