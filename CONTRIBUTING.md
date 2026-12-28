# Contributing

Ideas, bug reports and pull requests are welcome.

## Report a problem

Please include the bike model, the iPhone model, the iOS version and what you see on the display. “Share log” in the settings helps a lot. **Look through the log first and never post the QR code, the Wi-Fi password or the serial number of your bike.**

## Add a language

1. Copy `Resources/de.lproj` to your language code, for example `Resources/fr.lproj`.
2. Translate the right-hand side in the three files. `%@` stands for a value. If the order changes, number them: `%2$@ … %1$@`.
3. Run `python3 tools/check_strings.py`. It lists missing texts.

The language then appears in the settings by itself. Turn instructions come from Valhalla in the languages listed in `Core/Route.swift`.

## Correct a country

Units, driving side, sign and shield colours are in `Core/Country.swift`. Add a line to `tests/main.swift` if you change something.

## Code

| Folder | Content |
|---|---|
| `App` | The app: pages of the display (`DashRenderer`, `MapRenderer`), navigation, sensors |
| `App/UI` | Views on the iPhone |
| `Core` | Logic without iOS, tested in `tests/main.swift` |
| `Link` | Connection to the bike and video |
| `Broadcast`, `Share` | Screen mirroring and share menu |
| `Shared` | Language and storage used by all parts |
| `tools` | Simulated display and automatic test |

- Texts for the rider are written in English inside `tr("…")`.
- The display is drawn with CoreGraphics on the CPU, because iOS allows no GPU work in the background. Keep it light.
- Nothing important belongs at the bottom centre of the display, some bikes cover it with a warning.
- Do not rename keys in `UserDefaults`, App Intents or stored files. People would lose their settings, automations and rides.
- Please do not add data taken from speed camera apps or other services whose terms forbid it.
- Run `tools/simtest.sh` before a pull request if you have a Mac.

Contributions are published under AGPL-3.0-or-later.
