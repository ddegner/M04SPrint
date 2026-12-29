# Changelog

## 1.1.0 (build 9)

- On Mac, choose **Launch when printing** in **Printer Settings → Automatic launch** to open M04S Print on demand. You can disable or remove the helper independently of **Launch at login**.
- **Quit after printing** lets you choose whether M04S Print stays open after a helper launch. It defaults to on. Opening the app yourself always keeps it running.

## 1.0.1 (build 5)

- Choose **Horizontal** or **Vertical** for photos on Mac and iPhone. Compare the printed dimensions in millimeters on diagrams at the same scale.
- On Mac, **File → Print Photo…** shows the live monochrome preview for the loaded roll and paper length. The system Print dialog offers **Photo Orientation** under **Printer Features**.
- On iPhone, **Share → Print to M04S** shows both photo sizes and starts in the photo’s original orientation.
- The GitHub release includes a Mac app for Apple silicon running macOS 26 or later. For an existing Mac queue, run `Scripts/enable-mac-print-options.sh` after starting the updated app to add the orientation choices.

## 1.0.0 (app version 1.0, build 2)

First source release of M04S Print for the Phomemo M04S.

- Print from the macOS system dialog through a local IPP queue, or from **Share → Print to M04S** on iPhone.
- Select a 53, 80, or 110 mm roll. Fit the print length to the content or set an explicit length.
- Choose Text or Photo rendering. Photo mode offers blue noise, Floyd–Steinberg, Atkinson, tone curves, and two contrast controls.
- Adjust darkness, trailing blank paper, and tear-off feed. The iPhone action shows the monochrome print preview.
- The Mac and iPhone icons use the same blue-noise dot pattern as Photo mode.

The repository contains the Xcode project and build instructions. Installing on a physical iPhone requires an Apple Developer team that supports App Groups.
