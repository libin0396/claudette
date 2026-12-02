#!/bin/sh
# Usage: sh desktop/package-macos.sh [output directory]
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${1:-"$here/../dist"}
app="$out/Claudette Desktop.app"
if [ -e "$app" ]; then
    printf '%s\n' "Output already exists: $app" >&2
    exit 1
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$here/app.py" "$here/bridge.py" "$app/Contents/Resources/"
cp "$here/../LICENSE" "$here/README.md" "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleDisplayName</key><string>Claudette Desktop</string>
    <key>CFBundleExecutable</key><string>ClaudetteDesktop</string>
    <key>CFBundleIdentifier</key><string>io.github.libin0396.claudette.desktop</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Claudette Desktop</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
cat > "$app/Contents/MacOS/ClaudetteDesktop" <<'LAUNCH'
#!/bin/sh
resource=$(CDPATH= cd -- "$(dirname -- "$0")/../Resources" && pwd) || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
for py in /Library/Frameworks/Python.framework/Versions/Current/bin/python3 \
          /opt/homebrew/bin/python3 /usr/local/bin/python3; do
    if [ -x "$py" ] && "$py" -c 'import sys, tkinter; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
        exec "$py" -B "$resource/app.py"
    fi
done
/usr/bin/osascript -e 'display alert "缺少 Python 和 Tk" message "请从 python.org 安装带 Tk 的 macOS Python 3.10 或以上版本，再重新打开 Claudette Desktop。" as warning'
exit 1
LAUNCH
chmod 755 "$app/Contents/MacOS/ClaudetteDesktop"
printf '%s\n' "$app"
