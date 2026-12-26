#!/usr/bin/env bash
# Runs the app's sound code (joining pieces, playing, saving) on macOS, in the WSML virtual machine.
# Linux has no AVFoundation, so ./check.sh can't cover it. Compiled directly: SwiftPM on Linux can't target macOS.
set -euo pipefail
cd "$(dirname "$0")"
export PATH=~/.local/share/swiftly/bin:$HOME/.local/bin:$PATH
kit=~/.swiftpm/swift-sdks/darwin.artifactbundle
dev=$kit/Developer
sdk=$dev/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
stubs=.build/mac-stubs
if [[ ! -f $stubs/ready ]]; then
  # The linker here is older than the SDK and stops at CPU names it doesn't know, so it gets a copy
  # of the library lists without them.
  mkdir -p $stubs
  (cd "$sdk/" && find usr System \( -name '*.tbd' -o -type l \) -print0) | rsync -a --from0 --files-from=- "$sdk/" $stubs/
  chmod -R u+w $stubs
  python3 - $stubs <<'PY'
import pathlib, re, sys
for p in pathlib.Path(sys.argv[1]).rglob("*.tbd"):
    if p.is_symlink(): continue
    s = p.read_text()
    t = re.sub(r"arm64e\.x1-[a-z-]+\s*,\s*", "", s)
    t = re.sub(r",\s*arm64e\.x1-[a-z-]+", "", t)
    if s != t: p.write_text(t)
PY
  touch $stubs/ready
fi
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
res=$dev/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift
flags=(-target x86_64-apple-macosx14.0 -sdk "$sdk" -swift-version 5 -Onone -suppress-warnings -resource-dir "$res")
swiftc "${flags[@]}" -parse-as-library -wmo -emit-module -emit-module-path "$out/EncoreCore.swiftmodule" -module-name EncoreCore \
       -emit-object -o "$out/core.o" Sources/EncoreCore/*.swift
swiftc "${flags[@]}" -I "$out" -wmo -emit-object -module-name devicecheck DeviceCheck/main.swift Sources/Encore/AudioWork.swift -o "$out/main.o"
"$kit/toolset/bin/ld64.lld" -arch x86_64 -platform_version macos 14.0 26.0 -syslibroot "$PWD/$stubs" -L "$res/macosx" -L "$PWD/$stubs/usr/lib/swift" \
       -rpath /usr/lib/swift -lSystem -lobjc -framework AVFoundation -framework AVFAudio -framework CoreMedia -framework CoreAudio -framework CoreFoundation -framework Foundation "$out/main.o" "$out/core.o" -o "$out/devicecheck" 2>&1 | grep -v warning || true
vm=(-o BatchMode=yes -o ConnectTimeout=8 -i ~/.local/share/wsml/runtime/config/guest/id_ed25519)
scp -q "${vm[@]}" -P 2222 "$out/devicecheck" wsm@127.0.0.1:/tmp/encore-devicecheck
timeout 100 ssh "${vm[@]}" -p 2222 wsm@127.0.0.1 '/tmp/encore-devicecheck; r=$?; rm -f /tmp/encore-devicecheck; exit $r'
