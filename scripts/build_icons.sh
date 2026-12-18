#!/usr/bin/env bash
set -euo pipefail

# Rasterize each launcher size directly from the opaque SVG artwork.
cd "$(dirname "$0")/../app"
render_icon() {
  gdk-pixbuf-thumbnailer --size "$1" branding/paste_icon.svg "$2"
}

render_icon 512 branding/drawable-nodpi/paste_icon.png
res=android/app/src/main/res
render_icon 48  "$res/mipmap-mdpi/ic_launcher.png"
render_icon 72  "$res/mipmap-hdpi/ic_launcher.png"
render_icon 96  "$res/mipmap-xhdpi/ic_launcher.png"
render_icon 144 "$res/mipmap-xxhdpi/ic_launcher.png"
render_icon 192 "$res/mipmap-xxxhdpi/ic_launcher.png"
