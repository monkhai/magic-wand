# MagicWand

Use your iPhone or iPad as a trackpad, keyboard and media remote for your Mac. Swipe to move the pointer, drag from the middle button to scroll with one thumb, or try the controls in practice mode without a Mac.

The Mac companion lives in the menu bar. Bonjour discovers nearby Macs. Both apps use the same Apple Account’s private CloudKit database to authenticate encrypted input between devices.

## Build

The targets support iOS and iPadOS 17+ and macOS 14+. The build was tested with Xcode 27.2 and XcodeGen 2.46.

1. In [product/project.yml](product/project.yml), replace `com.example.magicwand` with a unique bundle ID base.
2. Run `xcodegen generate --spec product/project.yml` and open `product/MagicWand.xcodeproj`.
3. Select your development team for both apps. In Signing & Capabilities, enable CloudKit and assign both apps the same iCloud container named `iCloud.<your bundle ID base>`.
4. Run `MagicWandMac` and `MagicWandPhone` on devices using the same Apple Account and local network. Grant Accessibility on the Mac and allow local network access when prompted.

Build both apps from this source with the same iCloud container. A build using your own container pairs only with a companion that uses that container.

## Tests

Run `product/Checks/run.sh` on a Mac for the device-free checks. For the onboarding and remote UI tests, select the `MagicWandPhone` scheme and an iPhone Simulator in Xcode, then choose Product → Test.
