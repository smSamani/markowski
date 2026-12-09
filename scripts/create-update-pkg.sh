#!/bin/bash
set -euo pipefail
app=${1:?Pass Markowski.app}
output=${2:?Pass an output .pkg path}
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")
identifier=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")
[[ "$identifier" == com.markview.app && "$version" =~ ^[0-9]+$ ]]
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/root"
ditto "$app" "$work/root/Markowski.app"
pkgbuild --analyze --root "$work/root" "$work/components.plist"
# Upgrade the Applications copy in place, including removal of obsolete resources.
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsRelocatable false' "$work/components.plist"
/usr/libexec/PlistBuddy -c 'Set :0:BundleOverwriteAction upgrade' "$work/components.plist"
pkgbuild --root "$work/root" --component-plist "$work/components.plist" \
    --install-location /Applications --identifier com.markview.app.installer \
    --version "$version" "$work/MarkowskiComponent.pkg"

# Installer asks the user to close the app through the usual document-save flow.
cat > "$work/Distribution.xml" <<XML
<installer-gui-script minSpecVersion="2">
  <title>Markowski</title>
  <options customize="never" hostArchitectures="arm64,x86_64"/>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <choices-outline><line choice="app"/></choices-outline>
  <choice id="app" visible="false"><pkg-ref id="com.markview.app.installer"/></choice>
  <pkg-ref id="com.markview.app.installer" version="$version">MarkowskiComponent.pkg</pkg-ref>
  <pkg-ref id="com.markview.app.installer"><must-close><app id="com.markview.app"/></must-close></pkg-ref>
</installer-gui-script>
XML
productbuild --distribution "$work/Distribution.xml" --package-path "$work" "$output"
