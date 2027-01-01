# Picks an SDK that can build SwiftUI. In the SDKs of macOS 27, @State is a macro whose plug-in is
# only in Xcode; the Command Line Tools also have an older SDK, which works without it.
if [ -z "${SDKROOT:-}" ] && ! xcodebuild -version >/dev/null 2>&1; then
    for sdk in /Library/Developer/CommandLineTools/SDKs/MacOSX26.*.sdk; do
        [ -d "$sdk" ] && export SDKROOT="$sdk"
    done
    [ -n "${SDKROOT:-}" ] || { echo "No macOS 26 SDK found. Install Xcode." >&2; exit 1; }
fi
