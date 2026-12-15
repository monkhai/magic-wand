<p align="center">
  <img src="Shared/Resources/AppIcon.icon/Assets/Wand.png" width="104" height="104" alt="MagicWand’s folded paper wand">
</p>

<h1 align="center">MagicWand</h1>

<p align="center"><strong>Everybody needs some help.</strong></p>

<p align="center">Your iPhone or iPad becomes a trackpad and keyboard for your Mac.</p>

<p align="center">
  <a href="https://magic-wand.monkhai.dev/">Website</a> &nbsp;&nbsp;
  <a href="https://magic-wand.monkhai.dev/downloads/MagicWand-1.0.zip">Download&nbsp;for&nbsp;Mac</a> &nbsp;&nbsp;
  <a href="https://magic-wand.monkhai.dev/#download">App&nbsp;Store&nbsp;(coming&nbsp;soon)</a>
</p>

<p align="center">
  <a href="docs/images/01-practice.png"><img src="docs/images/01-practice.png" width="18%" alt="Practice moving the pointer on your iPhone"></a>
  <a href="docs/images/02-keyboard.png"><img src="docs/images/02-keyboard.png" width="18%" alt="Type with the trackpad above the keyboard"></a>
  <a href="docs/images/03-scroll.png"><img src="docs/images/03-scroll.png" width="18%" alt="Scroll with one thumb from the middle button"></a>
  <a href="docs/images/04-controls.png"><img src="docs/images/04-controls.png" width="18%" alt="Click, scroll and play or pause below the trackpad"></a>
  <a href="docs/images/05-connect.png"><img src="docs/images/05-connect.png" width="18%" alt="Connect both devices with the same Apple Account"></a>
</p>

I made this for myself. I was tired of getting off the sofa to hit the space bar.

My favorite bit is the middle button. Start a swipe there and the whole screen becomes a scroll wheel. You can even reverse halfway through without lifting your thumb.

## How it works

Click the wand in the Mac menu bar and grant Accessibility so it can move the pointer and type. On your iPhone or iPad, pick your Mac.

Bonjour finds Macs on the same Wi-Fi. Both devices need the same Apple Account to pair. They get a shared key from your private CloudKit database, so there’s no PIN to type or Bluetooth pairing to fuss with.

Your input travels over Wi-Fi, encrypted with TLS. When available, Bluetooth and a direct peer-to-peer Wi-Fi link carry extra encrypted copies. Your Mac uses the first valid copy of each event and ignores the rest, so one click stays one click.

## Building from source

I used Xcode 27.2. The apps run on iOS and iPadOS 17+ and macOS 14+.

1. Open [MagicWand.xcodeproj](MagicWand.xcodeproj). In the project’s **Build Settings**, replace `com.example.magicwand` in `MAGICWAND_BUNDLE_BASE` with your own unique bundle ID base.
2. In **Signing & Capabilities**, select your Apple Developer team for both app targets. Enable CloudKit and assign both the same container, `iCloud.<your bundle ID base>`.
3. Run `MagicWandMac` on your Mac and `MagicWandPhone` on your iPhone or iPad. Build both from source so they use the same iCloud container and environment.

To play with the gestures without pairing, run the phone app in Simulator and tap **Try the Controls**.

Run `./Tests/run.sh` for the local checks. For UI tests, select the `MagicWandPhone` scheme and an iPhone Simulator in Xcode, then choose **Product → Test**.

## Project layout

| Folder | What’s inside |
| --- | --- |
| [iOS](iOS/) | iPhone and iPad app, gestures, keyboard and onboarding |
| [macOS](macOS/) | Menu bar companion and mouse, keyboard and media input |
| [Shared](Shared/) | Pairing, encrypted transport, input protocol and shared artwork |
| [Tests](Tests/) | Local checks and iOS UI tests |

The Xcode project is checked in. If you change [project.yml](project.yml), run `xcodegen generate` from the repo root.

## License

No license has been added yet.
