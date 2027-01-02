# CFDash

**Map, navigation, music and ride data from your iPhone on the display of your CFMOTO. It keeps running while the iPhone is locked in your pocket.**

![The map page on the display](docs/img/display-map-day.jpg)

[Website with more pictures](https://jonas-konrad.github.io/cfdash/) · [Install it](#install-it) · [How it works](#how-it-works) · [What is new](CHANGELOG.md) · [Contribute](CONTRIBUTING.md) · [Privacy](PRIVACY.md)

> CFDash is an independent hobby project. It is not made, endorsed or supported by CFMOTO, Carbit, Apple or Spotify. Use it at your own risk and set it up before you ride.

## What it does

- **Four pages on the display:** map, map and music, music, ride data. Switch them with a double press of ▲ or ▼ on the handlebar, the Action button or Siri.
- **Navigation:** fastest, most efficient, without motorways, twisty or as twisty as possible, compared before the ride by time, distance and share of bends, with lane guidance, speed limits, voice and automatic rerouting. Without a network an arrow leads back to the route. Search with Apple Maps in the app, or share a route from Google Maps or Apple Maps to CFDash.
- **Tours:** round trips from your position with a length and direction of your choice, import GPX files from other apps or ride one of your own rides again.
- **Bend warning:** a sign on the display before tight bends of the route, estimated from the map.
- **Ride data:** lean angle, speed, distance and altitude. Every ride is stored on the iPhone and can be exported as GPX, all together as a backup. Optional: an evaluation of all bends.
- **On the way:** rain and ice warning, fuel stations along the route, elevation profile, offline map.
- **Music:** cover, title and controls for Spotify (needs Spotify Premium and your own free client ID, the app explains how).
- **Screen mirroring:** shows any other app on the display while the iPhone is unlocked.
- **Starts by itself:** with a Shortcuts automation as soon as the iPhone joins the bike's Wi-Fi. It can start your speed camera app too and shows whether that app is still running.

## How it works

1. **Connect.** The display opens its own Wi-Fi and shows a QR code. You scan it once, after that the iPhone joins by itself.
2. **Draw.** CFDash does not need to mirror the iPhone. It draws its own picture, made for the shape of the display, from your position, the route and the map. That is why it goes on while the iPhone is locked.
3. **Send.** The picture goes to the bike as a video over its Wi-Fi, the same way the official app does it. Nothing is plugged in and nothing on the bike is changed.
4. **Ride.** Routes, map and weather come over the mobile network. Without a network, CFDash keeps showing the route it has loaded and points back to it if you leave it.

**How it finds the twisty road:** for every bend CFDash estimates from the map how far you would lean at the speed limit. The share of bends is the part of the route where that lean is worth it. Towns do not count, and roads ridden twice are taken off. “As twisty as possible” tries several detours and keeps the one with the most bends, so it can take about 20 seconds.

| Round trip | Compare routes | Lean angle | Passport |
|---|---|---|---|
| ![Round trip](docs/img/app-loop.jpg) | ![Comparing routes](docs/img/app-plan.jpg) | ![A stored ride](docs/img/app-ride.jpg) | ![Passport](docs/img/app-pass.jpg) |

## Made for Europe

| | |
|---|---|
| Language | English and German, selectable in the settings. [Adding one](CONTRIBUTING.md#add-a-language) means translating one text file. |
| Units | Kilometres or miles. They switch automatically when you ride into the UK. |
| Speed limit signs | White or yellow ground, depending on the country |
| Road numbers | Shields in the colours of the country |
| Roundabouts | Drawn clockwise where people drive on the left |
| Tolls | Can be avoided |

Something is wrong in your country? Everything about signs and shields is in [`Core/Country.swift`](Core/Country.swift). Please open an issue or a pull request.

## Which bikes

| Bike | State |
|---|---|
| CFMOTO 675SR-R (display CFDL16, 800 × 386) | Tested on the real bike |
| Other CFMOTO models that connect to the phone with a QR code (MotoPlay / EasyConnect) | Should work, not tested. Displays with another shape show the picture centred with black bars. |

Still to be confirmed on the road, also on the 675SR-R: handlebar buttons, lean angle, screen mirroring and long rides with a locked iPhone. So far these ran in the simulator and at a standstill. The functions new in 0.8 (route comparison, round trips, GPX tours, the way back without a network and the bend warning) have only run in the simulator.

If you try another model, please [tell us](../../issues) whether it works. The iPhone needs iOS 17 or later.

## Install it

CFDash is not in the App Store. You install the finished app file with a free tool on a Windows PC or a Mac. A free Apple ID is enough.

**With Sideloadly**

1. Install [Sideloadly](https://sideloadly.io) on the computer.
2. Download [CFDash.ipa](https://github.com/Jonas-Konrad/cfdash/releases/latest/download/CFDash.ipa).
3. Connect the iPhone by cable, drag the file into Sideloadly, enter your Apple ID and press Start. Keep the app extensions, the share menu and screen mirroring need them.
4. On the iPhone, trust your Apple ID under Settings, General, VPN & Device Management, and switch on Developer Mode under Settings, Privacy & Security.

**With AltStore Classic**

Install [AltStore Classic](https://faq.altstore.io/altstore-classic), then open this link on the iPhone: [Add CFDash to AltStore](https://altstore.io/source/github.com/Jonas-Konrad/cfdash/releases/latest/download/altstore.json). New versions then appear in AltStore. If the link does not open, add this address under Sources:

```
https://github.com/Jonas-Konrad/cfdash/releases/latest/download/altstore.json
```

**Good to know**

- With a free Apple ID, Apple lets an app run for 7 days. Both tools can renew it by themselves while the computer is on and reaches the iPhone. Your rides and settings stay.
- Sideloadly and AltStore are made by others and sign in with your Apple ID. You can use a second Apple ID for that.
- The finished app file is new. If something does not work with it, please [tell us](../../issues).

## Build it

Only if you want to change the code. You need a Mac.

1. Install Xcode from the App Store, then `brew install xcodegen`.
2. Download the code: `git clone https://github.com/Jonas-Konrad/cfdash.git && cd cfdash`
3. Create a file `Local.xcconfig` with your own values. The bundle ID has to be unique, so invent one:
   ```
   DEVELOPMENT_TEAM = ABCDE12345
   CFDASH_BUNDLE_ID = com.example.mydash
   ```
   You find the team ID in Xcode under Settings, Accounts, or in the signing settings of the project.
4. Run `xcodegen generate` and open `CFDash.xcodeproj`.
5. Connect the iPhone, switch on Developer Mode on it (Settings, Privacy & Security), choose it in Xcode and press Run.
6. On the iPhone, trust your certificate under Settings, General, VPN & Device Management.

With a paid developer account the app can join the bike's Wi-Fi by itself, see [`Config.xcconfig`](Config.xcconfig).

## First ride

1. Switch the ignition on and open the page with the QR code on the display.
2. Scan it in CFDash. If it is hard to scan, take a photo and choose “Read QR code from a photo”.
3. Join the Wi-Fi of the bike once in the iPhone settings and leave “Auto-Join” on. CFDash shows the password to copy.
4. Close the CFMOTO app completely, because only one app can talk to the display.
5. Allow location. iOS needs it to keep the picture running while the iPhone is locked.

From then on: ignition on, open the QR page, ride.

## What does not work

- The bike sends no engine data over this connection, so there is no rpm, fuel or tyre pressure.
- Routes do not know live traffic.
- The lean angle is calculated from GPS speed and the gyroscope. It is a good estimate, not a measuring instrument.
- Some displays only accept the connection while the QR page is open.

## Test without a bike

`tools/simtest.sh` builds the app for the simulator, runs the logic tests, takes screenshots and lets the app talk to [fakedash](tools/fakedash/README.md), a simulated display.
On a real iPhone in the same Wi-Fi as your Mac, fakedash works too.

## Credits and licence

[AGPL-3.0-or-later](LICENSE). If you publish a changed version, you have to publish its source code too.

- `Link/` comes from [cfmoto-ios](https://github.com/BertilM11/cfmoto-ios), which builds on [OpenCfMoto](https://github.com/zanderp/open-cfmoto). `Link/BikeLink.swift` was changed.
- `tools/fakedash/` comes from [RoadTrip](https://github.com/Kevinparra535/opencfmoto-ios).
- Map data © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors, tiles by [OpenFreeMap](https://openfreemap.org) and [OpenMapTiles](https://openmaptiles.org).
- Routes by [Valhalla](https://github.com/valhalla/valhalla) on the public server of [FOSSGIS](https://www.fossgis.de). It is run by volunteers, so please keep requests rare. A fork with many users should run its own server.
- Weather and elevation by [Open-Meteo](https://open-meteo.com) (CC BY 4.0), search and place names by Apple Maps.
- The website uses the font [Barlow](https://github.com/jpt/barlow) (SIL Open Font License).

CFMOTO, Apple, Spotify and other names belong to their owners and are used here only to say what CFDash works with.
