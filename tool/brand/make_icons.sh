#!/bin/sh
# Resizes the images rendered by render_icons_test.dart into the iOS,
# Android and web icon and splash slots. Run from the project root:
#
#   flutter test tool/brand/render_icons_test.dart && sh tool/brand/make_icons.sh
set -e
OUT=tool/brand/out
IOS=ios/Runner/Assets.xcassets/AppIcon.appiconset
RES=android/app/src/main/res

# iOS icons must be opaque: go through JPEG to drop the alpha channel.
sips -s format jpeg -s formatOptions 100 "$OUT/app_icon_1024.png" --out "$OUT/opaque.jpg" >/dev/null
sips -s format png "$OUT/opaque.jpg" --out "$OUT/app_icon_opaque.png" >/dev/null
for spec in 1024x1024@1x:1024 20x20@1x:20 20x20@2x:40 20x20@3x:60 29x29@1x:29 29x29@2x:58 29x29@3x:87 \
  40x40@1x:40 40x40@2x:80 40x40@3x:120 60x60@2x:120 60x60@3x:180 76x76@1x:76 76x76@2x:152 83.5x83.5@2x:167; do
  name=${spec%%:*}; px=${spec##*:}
  sips -z "$px" "$px" "$OUT/app_icon_opaque.png" --out "$IOS/Icon-App-$name.png" >/dev/null
done

# Android launcher icons (rounded square, transparent corners).
for spec in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  d=${spec%%:*}; px=${spec##*:}
  sips -z "$px" "$px" "$OUT/app_icon_rounded_1024.png" --out "$RES/mipmap-$d/ic_launcher.png" >/dev/null
done

# Web.
sips -z 192 192 "$OUT/app_icon_rounded_1024.png" --out web/icons/Icon-192.png >/dev/null
sips -z 512 512 "$OUT/app_icon_rounded_1024.png" --out web/icons/Icon-512.png >/dev/null
sips -z 192 192 "$OUT/app_icon_opaque.png" --out web/icons/Icon-maskable-192.png >/dev/null
sips -z 512 512 "$OUT/app_icon_opaque.png" --out web/icons/Icon-maskable-512.png >/dev/null
sips -z 32 32 "$OUT/app_icon_rounded_1024.png" --out web/favicon.png >/dev/null

# Splash bolt: iOS launch image at 1x/2x/3x (64 pt wide), Android drawable.
L=ios/Runner/Assets.xcassets/LaunchImage.imageset
cp "$OUT/splash_bolt_3x.png" "$L/LaunchImage@3x.png"
sips -z 217 128 "$OUT/splash_bolt_3x.png" --out "$L/LaunchImage@2x.png" >/dev/null
sips -z 109 64 "$OUT/splash_bolt_3x.png" --out "$L/LaunchImage.png" >/dev/null
mkdir -p "$RES/drawable-nodpi"
cp "$OUT/splash_bolt_3x.png" "$RES/drawable-nodpi/launch_bolt.png"
rm -f "$OUT/opaque.jpg"
echo done
