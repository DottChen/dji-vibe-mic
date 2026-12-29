#!/bin/bash
# Build the pinned, replaceable libusb from its original release archive.
set -euo pipefail
cd "$(dirname "$0")"
version=1.0.30
archive="Dependencies/libusb-$version.tar.bz2"
digest=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
printf '%s  %s\n' "$digest" "$archive" | /usr/bin/shasum -a 256 -c -
mkdir -p .build/usb/include/libusb-1.0 .build/usb/lib
tar -xjf "$archive" -C .build "libusb-$version/libusb" "libusb-$version/Xcode/config.h"
cd ".build/libusb-$version"
cp -X libusb/libusb.h ../usb/include/libusb-1.0/
# The upstream Xcode configuration selects the Darwin and POSIX backends.
clang -dynamiclib -std=gnu11 -O2 -mmacosx-version-min=26.0 -fvisibility=hidden \
    -Wl,-headerpad_max_install_names -install_name @rpath/libusb-1.0.0.dylib \
    -compatibility_version 1 -current_version 4.0.0 -I Xcode -I libusb \
    libusb/{core,descriptor,hotplug,io,strerror,sync}.c \
    libusb/os/{events_posix,threads_posix,darwin_usb}.c \
    -framework CoreFoundation -framework IOKit -framework Security \
    -o ../usb/lib/libusb-1.0.0.dylib
