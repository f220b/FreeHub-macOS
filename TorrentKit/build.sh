#!/bin/zsh
# Builds TorrentKit.xcframework for macOS (arm64): libtorrent (static) + the ObjC wrapper.
# Consumers see only TorrentKit.h; no Boost/libtorrent headers needed at app build time.
# Needs: Xcode, `brew install cmake boost`. Usage: TorrentKit/build.sh
# Rerun whenever anything in TorrentKit/ or the version below changes.
set -euo pipefail
LIBTORRENT_TAG=v2.1.2
HERE=${0:A:h}; OUT=$HERE/.build; SRC=$OUT/libtorrent
if [[ ! -d $SRC ]]; then
  git clone -q --depth 1 --branch $LIBTORRENT_TAG --recurse-submodules --shallow-submodules \
    https://github.com/arvidn/libtorrent.git $SRC
fi
[[ $(git -C $SRC describe --tags) == $LIBTORRENT_TAG ]] || { echo "$SRC is not $LIBTORRENT_TAG; delete it and rerun"; exit 1; }
# One local change to libtorrent (the reason is in the patch): applied once, skipped when it is already in.
PATCH=$HERE/libtorrent-first-piece.patch
git -C $SRC apply --reverse --check $PATCH 2>/dev/null || git -C $SRC apply $PATCH
BOOST=$(brew --prefix boost)
DEFS=(-DBOOST_ASIO_HAS_STD_CHRONO -DBOOST_ASIO_NO_DEPRECATED -DBOOST_EXCEPTION_DISABLE -DBOOST_SYSTEM_USE_UTF8
      -DTORRENT_ABI_VERSION=100 -DTORRENT_USE_RTC=0 -D_FILE_OFFSET_BITS=64 -DTORRENT_HAVE_MMAP=0 -DNDEBUG)

# ponytail: arm64 only; for Intel, build a second arch and `lipo -create` the two .a files.
dir=$OUT/build-macosx
# TLS/crypto lookups off so the lib has no dylib dependencies, same as the iOS build (which finds none).
cmake -S $SRC -B $dir -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_STANDARD=17 \
  -DBoost_ROOT=$BOOST -DBUILD_SHARED_LIBS=OFF -Ddeprecated-functions=OFF -Dwebtorrent=OFF \
  -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON -DCMAKE_DISABLE_FIND_PACKAGE_LibGcrypt=ON \
  -DCMAKE_CXX_FLAGS="-I$BOOST/include -DTORRENT_HAVE_MMAP=0 -DNDEBUG" >/dev/null
cmake --build $dir --config Release -j $(sysctl -n hw.ncpu) >/dev/null
xcrun -sdk macosx clang++ -c $HERE/TorrentKit.mm -o $dir/TorrentKit.o -target arm64-apple-macos26.0 -std=gnu++17 -O2 -fobjc-arc \
  -fvisibility=hidden -I$HERE/include -I$SRC/include -I$BOOST/include $DEFS
libtool -static -o $dir/libTorrentKit.a $dir/TorrentKit.o $dir/libtorrent-rasterbar.a

HDR=$OUT/headers; rm -rf $HDR $HERE/TorrentKit.xcframework; mkdir -p $HDR
cp $HERE/include/TorrentKit.h $HDR/
printf 'module TorrentKit {\n  header "TorrentKit.h"\n  link "c++"\n  link framework "SystemConfiguration"\n  export *\n}\n' > $HDR/module.modulemap
xcodebuild -create-xcframework -library $dir/libTorrentKit.a -headers $HDR -output $HERE/TorrentKit.xcframework
