<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/hero.png">
    <img src="docs/images/hero.png" width="100%" alt="MagicWand. Everybody needs some help.">
  </picture>
</p>

<p align="center"><strong>Your iPhone or iPad becomes a trackpad and keyboard for your Mac.</strong></p>

<p align="center">
  <a href="https://magic-wand.monkhai.dev/"><img src="docs/images/website.png" width="120" alt="Website"></a>
  <a href="https://magic-wand.monkhai.dev/downloads/MagicWand-1.0.zip"><img src="docs/images/mac.png" width="188" alt="Download for Mac"></a>
  <a href="https://apps.apple.com/us/app/magicwand-trackpad-for-mac/id6847561129"><img src="docs/images/store.png" width="128" alt="App Store"></a>
</p>

## How it works

<p>
  <picture>
    <source media="(prefers-reduced-motion: reduce)" srcset="Shared/Resources/FoldedWand.png">
    <img align="right" width="23%" src="docs/images/folding-wand.gif" alt="The paper wand folding into shape during setup">
  </picture>
</p>

Click the wand in your Mac’s menu bar and enable MagicWand under **Accessibility**. Now open the app on your iPhone or iPad and pick your Mac.

My favorite bit is the middle button. Start a swipe there and the whole screen becomes a scroll wheel. You can even reverse halfway through without lifting your thumb.

Bonjour finds Macs on the same Wi-Fi. Devices on the same Apple Account pair using a key from your private CloudKit database. No PIN, no Bluetooth setup.

Your input travels over Wi-Fi, encrypted with TLS. Bluetooth and a direct Wi-Fi link can carry extra encrypted copies. Your Mac uses the first valid copy, so one click stays one click.

![MagicWand on iPhone showing pointer practice, the keyboard, one-thumb scrolling, playback controls and pairing](docs/images/screenshots.png)

<details>
<summary><strong>Building from source &amp; project layout</strong></summary>

### Building from source

1. Open [MagicWand.xcodeproj](MagicWand.xcodeproj) in Xcode. In **Build Settings**, replace `com.example.magicwand` in `MAGICWAND_BUNDLE_BASE` with your own bundle ID base.
2. In **Signing & Capabilities**, pick your team for both app targets and give them the same CloudKit container, `iCloud.<your bundle ID base>`.
3. Run `MagicWandMac` on your Mac and `MagicWandPhone` on your iPhone or iPad. Build both from source so they use the same iCloud container and environment.

To try the gestures without pairing, run the phone app in Simulator and tap **Try the Controls**.

Run `./Tests/run.sh` for local checks. For UI tests, select the `MagicWandPhone` scheme and an iPhone Simulator, then choose **Product → Test**.

### Project layout

| Folder | What’s inside |
| --- | --- |
| [iOS](iOS/) | iPhone and iPad app, gestures, keyboard and onboarding |
| [macOS](macOS/) | Menu bar companion and mouse, keyboard and media input |
| [Shared](Shared/) | Pairing, encrypted transport, input protocol and shared artwork |
| [Tests](Tests/) | Local checks and iOS UI tests |
| [docs](docs/) | Store screenshots and the [README artwork generator](docs/render.cjs) |

If you change [project.yml](project.yml), run `xcodegen generate` from the repo root.

</details>

## License

MIT. See [LICENSE](LICENSE).
