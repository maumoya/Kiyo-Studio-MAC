/* The one place the Kiyo Studio for Mac version lives. kiyoctl (kiyoctl.c), the app (driver/genproj.py
   writes it into the Xcode project) and the installer (installer/build-pkg.sh) all read it from here.
   scripts/check-version.sh, run in CI, fails when any copy drifts from it. */
#ifndef KIYO_VERSION_H
#define KIYO_VERSION_H
#define KIYO_VERSION "0.5.1"
#define KIYO_BUILD 29
#endif
