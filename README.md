# M04S Print

<img src="Mac/Assets.xcassets/AppIcon.appiconset/AppIcon-256.png" width="112" height="112" alt="M04S Print app icon with a dithered sphere on thermal paper">

M04S Print is an independent app for printing to the Phomemo M04S over Bluetooth LE. Print from the normal macOS Print dialog through a local IPP queue, or share an image or PDF to **Print to M04S** on iPhone.

Choose a **53 mm**, **80 mm**, or **110 mm** roll. The loaded roll sets the width. The default layout fits the content across the roll and calculates how much paper to feed. Photo mode offers blue-noise grain, tone curves, and contrast controls.

## How it works

On macOS, the menu bar app runs a local IPP service using PAPPL. The system Print dialog sends the job and the selected printer options to that service. On iPhone, the Share action opens an image or PDF, renders a preview, and uses the printer selection shared with the app.

Both paths use the same Swift print engine to lay out each page at 300 dpi. The printer can heat each dot or leave it blank. For photos, the renderer applies the selected contrast and tone settings to the grayscale image, then uses dithered dots to make intermediate tones. The engine packs the dots into rows, uses LZO1X compression when the printer supports it and the data gets smaller, and paces the Bluetooth writes to keep the print buffer supplied.

The app icon shows a sphere on a torn strip of thermal paper. Its square dots come from the same blue-noise threshold array as Photo mode. Each point on the sphere has a grayscale value. Comparing that value with its threshold leaves more black dots in the shadows and more paper visible in the highlights. The pattern is drawn from the [shared Swift renderer](Sources/M04SCore/BlueNoise.swift) by the [icon generator](Scripts/GenerateAppIcon.swift).

## Build from source

Use Xcode 27. The Mac app targets macOS 26 or later and was verified on Apple silicon. The iPhone app targets iOS 17 or later. Open `M04SPrint.xcodeproj` from the project directory. Run `xcodegen generate` when changing `project.yml`.

### Mac

Install Homebrew’s OpenSSL 3 and pkgconf, then build the pinned PAPPL library. Set `M04S_OPENSSL_PREFIX` to use an existing OpenSSL 3 installation.

```sh
brew install openssl@3 pkgconf
bash Scripts/bootstrap-pappl.sh
```

In Xcode, select **M04S Mac → My Mac** and run. The printer icon appears in the menu bar.

### iPhone

Installing on a physical iPhone requires an Apple Developer team with App Groups support. The app and the print action use the same App Group to share the selected printer and settings. [Apple’s App Groups documentation](https://developer.apple.com/documentation/xcode/configuring-app-groups)

1. Copy `Config/LocalSigning.example.xcconfig` to `Config/LocalSigning.xcconfig`.
2. Set `DEVELOPMENT_TEAM` to your team ID and `M04S_IOS_BUNDLE_ID` to your unique bundle identifier, for example `com.example.m04sprint`. The action’s bundle identifier appends `.PrintAction`.
3. Register `group.` followed by your app bundle identifier, or set `M04S_APP_GROUP` to a group you manage. Enable that group for both App IDs. [Register an App Group](https://developer.apple.com/help/account/identifiers/register-an-app-group/)
4. Sign in to your Apple Developer account in Xcode, choose **M04S iOS** and your connected iPhone, and run. Open **M04S Print** and grant Bluetooth access when prompted.

## Print on Mac

1. Open **Printer Settings** from the menu bar printer icon. Choose **Find Printer**, select the M04S, and set **Loaded roll** to the width in the printer.
2. While M04S Print is running, add its local queue and install the printer controls. Run these commands from the project directory on the Mac that will print.

   ```sh
   lpadmin -p Phomemo_M04S -D 'Phomemo M04S' -E \
     -v ipp://127.0.0.1:8631/ipp/print -m everywhere -o printer-is-shared=false
   bash Scripts/enable-mac-print-options.sh
   ```

   For a queue already added through **System Settings → Printers & Scanners**, find its name with `lpstat -v` and pass it to `enable-mac-print-options.sh`.
3. Choose **Phomemo M04S** in the normal Print dialog. Open **Printer Options → Printer Features** and choose **Phomemo M04S** under **Feature Sets**. Select **Rendering → Photo** for dithering, tone, and contrast. **Use app setting** follows the defaults from the menu bar app.
4. Leave **Roll Length** on **Fit Content to Roll** to size the print to the visible content. In Preview, choose **Scale to Fit → Print Entire Image** to include the full photo. For an exact length or intentional margins, choose **Roll Length → Use Paper Size** and choose a size or enter a custom length with the loaded roll width.
5. In **Photo Orientation**, choose **Horizontal** to place the photo’s long edge across the roll or **Vertical** to place it along the roll. **As Sent** follows the app’s page layout. Run `Scripts/enable-mac-print-options.sh` again for an existing queue to add this control.

To compare the finished photo sizes first, choose **Print Photo…** in the M04S menu bar menu and open an image. The dialog shows both orientations at the same scale with their dimensions in millimeters. Changing the loaded roll or custom length recalculates both sizes and updates the monochrome preview. The Print dialog in other apps previews their submitted page. M04S applies its roll layout when it receives that job.

Keep the menu bar app running while a job prints. The raster format can encode about 5.5 m per page at 300 dpi. Practical length depends on the remaining paper and printer firmware.

### Automatic launch on Mac

Open **Printer Settings → Automatic launch** from the printer menu.

- **Launch at login** opens M04S Print when you sign in.
- **Launch when printing** installs a small helper for your account. It opens M04S Print in the background when you send a job to its local print queue. If macOS reaches the queue before the app is ready, leave the job queued for the next retry.
- **Quit after printing** is available when **Launch when printing** is on. By default, the app quits once the Mac queue and the app’s print service have both been idle for three seconds. Turn this option off to keep M04S Print in the menu bar after the last job.

When you open the app yourself or launch it at login, it stays open. Opening **Printer Settings** or **Print Photo…** during a background job also keeps the app open.

The helper is optional. It watches for changes to the local CUPS logs without reading their contents and checks your active jobs for the M04S queue. Turning off **Launch when printing** stops the helper and removes its login registration. **Remove Helper…** also deletes the installed helper from your account. Your printer, queued jobs, and other settings stay intact. Turn the switch back on to reinstall it.

If you have an older helper, turn **Launch when printing** off and back on once to install the version that supports automatic quit.

## Print on iPhone

In Photos or Files, share an image or PDF and choose **Print to M04S** in the action list. Tap **Find Printer** and select your M04S the first time. Choose the loaded roll and check the length in the preview. Use **Print Options → Roll Length → Custom Length** for an exact length. Keep the action open while the printer receives the job.

## Photo calibration

Choose **Photo** under **Rendering** to pick **Floyd–Steinberg**, **Atkinson**, or **Blue noise**. **Auto contrast** adjusts the overall tonal range. **Increase local contrast** emphasizes edges and nearby details. Both switches start off.

On the 110 mm roll, **Calibrated 110 mm** applies a tone curve estimated from gray swatches printed on the test roll. It works with **Floyd–Steinberg** and **Blue noise**, with separate curves for **Light** and **Normal** darkness.

The calibration strip compares three renderings and includes a 30 mm scale and solid bars for checking banding. In Preview, choose **110 × 50 mm**, **100%**, and **Roll Length → Use Paper Size**. On iPhone, share the PNG from Files with **Print to M04S** and choose the 110 mm roll. [Calibration strip](Calibration/M04S%20Photo%20Calibration.png)

## Checks

Run `swift test` for the raster encoding, PDF rendering, and printer status tests. The GitHub Actions workflow also builds the Mac app and the iPhone app with its print action.

While the Mac app is running, query its local IPP queue.

```sh
ipptool -tv ipp://127.0.0.1:8631/ipp/print /usr/share/cups/ipptool/get-printer-attributes.test
```

If the printer is busy, close other apps connected to it over Bluetooth. After an interrupted print, check the paper and the Mac print queue before submitting again.

To regenerate the icons from the shared blue-noise array, run the following from the project directory.

```sh
mkdir -p .build
swiftc -O Sources/M04SCore/BlueNoise.swift Scripts/GenerateAppIcon.swift -o .build/generate-app-icon
.build/generate-app-icon
```

## License

The app source is available under the MIT License. [License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md) · [Release notes](CHANGELOG.md)
