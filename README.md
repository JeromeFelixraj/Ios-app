# Prism Rift for iPhone (Swift, ARKit, RealityKit)

The iPhone version of Prism Rift, the local multiplayer AR laser tag game. It matches Android 0.6.0 and
joins the same rooms: iPhones and Android phones can play together on one Wi-Fi or hotspot.

> **Status: written, not yet compiled.** There was no Mac available, so this project has never been
> through Xcode. The game core (rules, protocol, room codes, scan matching, drones, model loader, sounds)
> compiles and passes 13 tests with Swift 6.1 on Linux (`swift test`). The iPhone layer (ARKit, RealityKit,
> SwiftUI, Vision, Network, Core Haptics) passes a syntax check only. Expect a few compile fixes on the first build.

## What's in it
- **Modes:** Solo drone hunt, Free for All (5 min, respawn 8 s), Clash Squad (RED vs BLUE rounds, downed + revive, first to 5).
- **Rooms:** up to 8 phones. The room creator's phone is the server (TCP 47777, one JSON object per line, same as `Net.kt`).
  The 7-letter room code encodes the host's local IP, identical to Android, so codes work across both.
- **Body scan:** a friend films you (front, turn, back, turn). Apple's on-device body-pose model finds your joints and the game
  stores torso and leg colour fingerprints in the Android format, so Android phones recognise iPhone players and the other way
  round. iPhones also store Apple Vision feature prints, used iPhone to iPhone.
- **6 guns** from the shared GLB models (pistol, SMG, rifle, sniper with scope, shotgun, LMG), with recoil, sway,
  reload choreography, per-beat reload sounds and haptics, and the same damage numbers as Android.
- **Game feel:** one tiered system for screen shake and Core Haptics, with Full / Reduced / Off settings (reduced also turns off flashes).

## Changes asked for in this round
- **Gun points straight.** The barrel runs straight down the view with no cant, and the tracer leaves the muzzle along the line
  into the crosshair, so shots no longer look diagonal.
- **Drones are real objects in your room** (ARKit world tracking). They stay where they are when you turn the phone, circle you,
  dodge sideways at random and when you aim at them, fire bolts at where you stand, and scouts dive at you. Half of each
  wave arrives from behind you; arrows at the screen edge point to drones you can't see.
- **Drones are much bigger:** scouts 0.75 m across, gunners 1.1 m, the wave-5 boss 2 m (in Android 0.6.0 they were drawn about 0.1–0.3 m, the boss 0.9 m).
- **New home screen** in the style of your reference: top tabs (Home, Armory, How to play), the selected gun turning in 3D in the
  middle with its name, a mode card on the right you flip with arrows, room-code join at the bottom left and a big PLAY button.

## Build it
You need **an Apple Developer account** (US$99 a year) to put it on an iPhone through TestFlight or the App Store, and one of:

**A. A Mac with Xcode 16 or newer**
1. Open `PrismRift.xcodeproj`.
2. Select the PrismRift target, Signing & Capabilities, choose your Team. Change the bundle ID if `co.peacehaven.prismrift` is taken.
3. Plug in an iPhone (XS or newer, iOS 18+), press Run. For the store: Product > Archive > Distribute App.

**B. No Mac: a cloud build service**
- `codemagic.yaml` is ready for [Codemagic](https://codemagic.io): push this folder to a GitHub repo, add it in Codemagic,
  run `ios-check` (proves it compiles, no signing), then connect App Store Connect and run `ios-testflight`.
- `.github/workflows/ios-build.yml` runs a free unsigned compile check on GitHub's Mac runners on every push.

## Play
1. Everyone joins the same Wi-Fi or one phone's hotspot. Allow "Local Network" when iOS asks, or rooms can't connect.
2. Pick a mode on the home screen. Solo starts straight away; the others create a room and show a code.
3. Friends type the code and tap Join room. Everyone taps **Scan my body**; a friend holds the phone.
4. The host taps **Start match**.

Hold the phone in landscape with the home indicator on the right (the app locks to that).

## Known limits
- Aim-down-sights doesn't zoom the camera (ARKit doesn't allow it); the sniper scope zooms the picture digitally instead.
- Android 0.7.0 is in progress in another thread. If its network messages change, `Core/RoomLogic.swift` and
  `App/AppModel.swift` need the same change.
- App Store review needs a privacy policy URL; the Android build's `docs/privacy-policy.md` applies (camera stays on the phone, no data collected).

## Layout
```
PrismRift.xcodeproj      Xcode 16 project (folder-synced, every file under PrismRift/ is included automatically)
PrismRift/Core           platform-independent game core (also built by Package.swift for tests)
PrismRift/Net            host server and client (Network.framework)
PrismRift/AR             ARKit session, gun rig, drones and effects, body tracking (Vision)
PrismRift/UI             SwiftUI screens and HUD
PrismRift/Audio          synthesised sound and Core Haptics
PrismRift/Resources      GLB models, app icon, privacy manifest
Support/Info.plist       camera and local-network permission texts, landscape, ARKit required
Tests/PrismCoreTests     `swift test`
```

## Credits

The gloved arms (Resources/Models/hands_*.glb) are based on "FPS AK-74m animations"
(https://sketchfab.com/3d-models/fps-ak-74m-animations-94be8385c402474cacd39bc096c6ca14)
by Cransh (https://sketchfab.com/ccransh), licensed under CC-BY-4.0
(http://creativecommons.org/licenses/by/4.0/). They were re-posed and cut to fit each gun.
