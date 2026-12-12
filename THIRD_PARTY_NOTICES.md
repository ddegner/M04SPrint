# Third-party notices

- The macOS app statically links PAPPL 1.4.12. M04S Print patches it to validate media names forwarded by CUPS. The patch includes upstream context covered by PAPPL’s license. [PAPPL release](https://github.com/michaelrsweet/pappl/releases/tag/v1.4.12) · [Patch](Scripts/pappl-cups-media.patch) · [License](LICENSES/PAPPL-LICENSE) · [Notice](LICENSES/PAPPL-NOTICE)
- The macOS app statically links OpenSSL 3 from Homebrew or a local installation. OpenSSL 3 uses the Apache License 2.0. [OpenSSL license](https://www.openssl-library.org/source/license/)
- The macOS build copies the PAPPL and OpenSSL license texts and the PAPPL notice into the app’s `Contents/Resources/Licenses` directory. It links to the CUPS library supplied by macOS.
- The shared Swift code implements blue-noise dithering using the void-and-cluster method described by Robert Ulichney and encodes the printer’s LZO1X data using the documented format. [Void-and-cluster paper](https://cv.ulichney.com/papers/1993-void-cluster.pdf) · [LZO format description](https://www.kernel.org/doc/html/latest/staging/lzo.html)
