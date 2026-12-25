# Where things come from

Every line of Swift, Metal, Python and C in this project was written for it. Nothing below was pasted in unless this page says so.

## Used in the app

| What | Holder and licence | Where |
|---|---|---|
| [Raspberry Pi 5 STEP model](https://datasheets.raspberrypi.com/rpi5/RaspberryPi5-step.zip) (RP-010083-CA-1) and its [version with the printed board](https://pip-assets.raspberrypi.com/categories/892-raspberry-pi-5/documents/RP-010082-CA-1-rpi-5%203D%20STEP%20-%20With%20Graphics%20large%20file.zip) (RP-010082-CA-1) | Copyright 2026 Raspberry Pi Ltd, MIT | The printed lettering of the board (`Stage/silk.png`), the positions of the small parts (`Stage/Passives.swift`) and the measurements of the Pi in `Stage/Twin.swift` |

The full licence text is inside the app, at the end of the sheet that opens from the name of the Pi. The model carries no guarantee of accuracy.

## Used on the Pi

| What | Holder and licence | Where |
|---|---|---|
| Layer shell protocol, version 4 | Copyright 2017 Drew DeVault, permissive, text kept at the top of the file | `Server/desktop/wlr-layer-shell.xml`, turned into C by `wayland-scanner` when the ripple is built |
| Python, `python3-cryptography`, `libwayland`, `grim` | Installed by Debian | Not copied, only called |

## Measured, not copied

The X1202 and its metal case are drawn from dimensions read in Geekworm's public files ([wiki](https://wiki.geekworm.com/X1202)). Those files are all rights reserved, so
none of them is in this project and the geometry was written by hand. The order of its five battery lights, the voltages they follow and the inputs come from the
[hardware page](https://wiki.geekworm.com/X1202_Hardware).

## Looked at on Inspora

[Inspora](https://www.inspora.design/) shows videos of other people's work. None of these came with source, and none was asked for. What the app took from each is an idea about motion or
order, built again from nothing for this drawing.

| Seen | By | What it became here |
|---|---|---|
| [Moving mountains](https://www.inspora.design/posts/moving-mountains) | [nicforey](https://x.com/nicforey/status/2117330727909883967) | The last minute of the four cores as a relief that stands on the processor |
| [Component anatomy](https://www.inspora.design/posts/component-anatomy) | [MSchwaibold](https://x.com/MSchwaibold/status/2097463320521445446) | The stack that opens into its layers, with thin lines to its readings |
| [Isometric keyboard](https://www.inspora.design/posts/isometric-keyboard) | [vansh1029](https://x.com/vansh1029/status/2107110007653421324) | Pins that rise under the finger |
| [Platinum card](https://www.inspora.design/posts/platinum-visa-card) | [shedsgns](https://x.com/shedsgns/status/2112973721011208264) | Line work that catches light as the drawing turns |
| [Drag to filter](https://www.inspora.design/posts/drag-to-filter-animation) | [UXzadriel](https://x.com/UXzadriel/status/2134318527167525234) | Dragging along the pins and the cells instead of pressing buttons |
| [Heart rate tracker](https://www.inspora.design/posts/heart-rate-tracker) | [serhandesign](https://x.com/serhandesign/status/2118018677840712138) | Dotted curves and one large number |
| [Rollback timeline](https://www.inspora.design/posts/rollback-timeline) | [builtbysasha](https://x.com/builtbysasha/status/2130016931444818098) | A finger on the chart takes the whole drawing back to that moment |
| [Synced parallax slider](https://www.inspora.design/posts/synced-parallax-slider) | [eduardbodak](https://x.com/eduardbodak/status/2130204888982278342) | One camera that flies between five pages while the status bar stays where it is |
| [Dither waves](https://www.inspora.design/posts/dither-waves) and [Particle climb](https://www.inspora.design/posts/particle-climb-hero) | [crisjav](https://x.com/_crisjav/status/2128203597745934750), [maanuhsea](https://x.com/maanuhsea/status/2131501719515480475) | Without a connection the drawing is dust, and it gathers again when the Pi answers |
| [SwiftUI edge glow](https://www.inspora.design/posts/swiftui-edge-glow) | [sucodeee](https://x.com/sucodeee/status/2124564089527578859) | One sweep of light round the screen when the adapter comes or goes |
| [Distortion waves](https://www.inspora.design/posts/distortion-waves-library) | [Jakubantalik](https://x.com/Jakubantalik/status/2122738787667349562) | The ring that runs through the board once the Pi confirmed a command |
| [Hold to delete](https://www.inspora.design/posts/hold-to-delete) | [AadiChowdhury7](https://x.com/AadiChowdhury7/status/2127794001277493723) | The three second hold that empties as soon as the finger leaves |
| [Deployment deck](https://www.inspora.design/posts/deployment-deck-cards) | [stoicdesignn](https://x.com/stoicdesignn/status/2127646050039267684) | Receipts as a deck that opens |
| [Source map](https://www.inspora.design/posts/source-map-component) | [flohoeller](https://x.com/flohoeller/status/2128439382818345045) | A pin and the wire that leads to whoever uses it |
| [Orbs](https://www.inspora.design/posts/orbs-components) | [AdityaSur11](https://x.com/AdityaSur11/status/2127968498181878211) | One shape that changes its material with the state instead of a set of pictures |
| [Glass recorder](https://www.inspora.design/posts/glass-recorder), [Dynamic release island](https://www.inspora.design/posts/dynamic-release-island), [Lift to pay](https://www.inspora.design/posts/lift-to-pay) | [kaolti](https://x.com/kaolti/status/2111575997359513751), [BrettFromDJ](https://x.com/BrettFromDJ/status/2120608286764593348), [PostiauxCharles](https://x.com/PostiauxCharles/status/2128443326667878645) | Glass kept for controls, the timed charge in the Dynamic Island |

## Read to learn, not used

Open code that was read while deciding how to build something. None of it is in the app, so none of it needs a notice.
Apple's ripple and advanced graphics samples (WWDC24 and WWDC26, MIT), DistortionWavesKit and BorderBeamKit by Jakub Antalik (MIT), Inferno and Vortex by Paul Hudson (MIT), VanishKit (MIT), surface-forge (MIT),
SlideToConfirm (MIT), HX-UI (Apache 2.0) and fabric-kit by Aditya Sur (MIT).

## Names

Raspberry Pi is a trademark of Raspberry Pi Ltd. This app is a personal project and is not made or approved by Raspberry Pi Ltd, Geekworm or Apple.
