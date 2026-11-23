#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/macDVI.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
PLUGINS="$CONTENTS/PlugIns"
APPEX="$PLUGINS/macDVIThumbnail.appex"
APPEX_CONTENTS="$APPEX/Contents"
APPEX_MACOS="$APPEX_CONTENTS/MacOS"
PREVIEW_APPEX="$PLUGINS/macDVIPreview.appex"
PREVIEW_CONTENTS="$PREVIEW_APPEX/Contents"
PREVIEW_MACOS="$PREVIEW_CONTENTS/MacOS"
ICON="$ROOT/Resources/macDVI.icns"
ARCH="$(uname -m)"

cd "$ROOT"
if [ -d "$ROOT/../postscript" ]; then
    (cd "$ROOT/../postscript" && cargo build --release)
fi
swift build -c release

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES" "$APPEX_MACOS" "$PREVIEW_MACOS"
cp ".build/release/macDVI" "$MACOS/macDVI"
cp "$ICON" "$RESOURCES/macDVI.icns"
cp -R "$ROOT/Resources/KaTeX" "$RESOURCES/KaTeX"

SHARED_RENDER_SOURCES=(
    "$ROOT/Sources/macDVI/DVIModel.swift"
    "$ROOT/Sources/macDVI/DVIByteReader.swift"
    "$ROOT/Sources/macDVI/DVIParser.swift"
    "$ROOT/Sources/macDVI/TeXFileLocator.swift"
    "$ROOT/Sources/macDVI/TeXGlyphMapper.swift"
    "$ROOT/Sources/macDVI/TFMFontMetric.swift"
    "$ROOT/Sources/macDVI/VirtualFont.swift"
    "$ROOT/Sources/macDVI/Type1Font.swift"
    "$ROOT/Sources/macDVI/PKFont.swift"
    "$ROOT/Sources/macDVI/GFFont.swift"
    "$ROOT/Sources/macDVI/NativePostScriptLoader.swift"
    "$ROOT/Sources/macDVI/ThumbnailPageRenderer.swift"
)

xcrun swiftc \
    -O \
    -application-extension \
    -parse-as-library \
    -target "${ARCH}-apple-macos13.0" \
    -Xcc -fmodule-map-file="$ROOT/Sources/CPostScript/module.modulemap" \
    -Xlinker -force_load -Xlinker "$ROOT/../postscript/target/release/libpostscript.a" \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -framework Foundation \
    -framework QuickLookThumbnailing \
    -framework CoreGraphics \
    -framework CoreText \
    -framework AppKit \
    -framework PDFKit \
    -o "$APPEX_MACOS/macDVIThumbnail" \
    "$ROOT/Sources/macDVIThumbnail/ThumbnailProvider.swift" \
    "${SHARED_RENDER_SOURCES[@]}"

cat > "$APPEX_CONTENTS/Info.plist" <<'APPEX_PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
    "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>macDVI Thumbnail</string>
    <key>CFBundleExecutable</key>
    <string>macDVIThumbnail</string>
    <key>CFBundleIdentifier</key>
    <string>local.macDVI.thumbnail</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>macDVIThumbnail</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLSupportedContentTypes</key>
            <array>
                <string>org.tug.tex.dvi</string>
                <string>org.tug.xetex.xdv</string>
                <string>com.adobe.postscript</string>
                <string>com.adobe.encapsulated-postscript</string>
            </array>
            <key>QLThumbnailMinimumDimension</key>
            <integer>0</integer>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.quicklook.thumbnail</string>
        <key>NSExtensionPrincipalClass</key>
        <string>ThumbnailProvider</string>
    </dict>
</dict>
</plist>
APPEX_PLIST

xcrun swiftc \
    -O \
    -application-extension \
    -parse-as-library \
    -target "${ARCH}-apple-macos13.0" \
    -Xcc -fmodule-map-file="$ROOT/Sources/CPostScript/module.modulemap" \
    -Xlinker -force_load -Xlinker "$ROOT/../postscript/target/release/libpostscript.a" \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -framework Foundation \
    -framework Quartz \
    -framework QuickLookUI \
    -framework UniformTypeIdentifiers \
    -framework CoreGraphics \
    -framework CoreText \
    -framework AppKit \
    -framework PDFKit \
    -o "$PREVIEW_MACOS/macDVIPreview" \
    "$ROOT/Sources/macDVIPreview/PreviewProvider.swift" \
    "$ROOT/Sources/macDVI/PreviewDocumentRenderer.swift" \
    "${SHARED_RENDER_SOURCES[@]}"

cat > "$PREVIEW_CONTENTS/Info.plist" <<'PREVIEW_PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
    "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>macDVI Quick Look</string>
    <key>CFBundleExecutable</key>
    <string>macDVIPreview</string>
    <key>CFBundleIdentifier</key>
    <string>local.macDVI.preview</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>macDVIPreview</string>
    <key>CFBundlePackageType</key>
    <string>XPC!</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>MacOSX</string>
    </array>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key>
        <dict>
            <key>QLIsDataBasedPreview</key>
            <true/>
            <key>QLSupportedContentTypes</key>
            <array>
                <string>org.tug.tex.dvi</string>
                <string>org.tug.xetex.xdv</string>
                <string>com.adobe.postscript</string>
                <string>com.adobe.encapsulated-postscript</string>
            </array>
            <key>QLSupportsSearchableItems</key>
            <false/>
        </dict>
        <key>NSExtensionPointIdentifier</key>
        <string>com.apple.quicklook.preview</string>
        <key>NSExtensionPrincipalClass</key>
        <string>PreviewProvider</string>
    </dict>
</dict>
</plist>
PREVIEW_PLIST

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
    "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>macDVI</string>
    <key>CFBundleIdentifier</key>
    <string>local.macDVI</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>macDVI</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleIconFile</key>
    <string>macDVI</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>dvi</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>org.tug.tex.dvi</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>TeX DVI Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
        </dict>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>xdv</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>org.tug.xetex.xdv</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>XeTeX XDV Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
        </dict>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>ps</string>
                <string>eps</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.postscript</string>
                <string>com.adobe.encapsulated-postscript</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>PostScript Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
        </dict>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>pdf</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>PDF Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
        </dict>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>svg</string>
                <string>svgz</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.svg-image</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>SVG Image</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
        </dict>
        <dict>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>md</string>
                <string>markdown</string>
                <string>mdown</string>
                <string>mkd</string>
                <string>mkdn</string>
            </array>
            <key>LSItemContentTypes</key>
            <array>
                <string>net.daringfireball.markdown</string>
            </array>
            <key>CFBundleTypeName</key>
            <string>Markdown Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>org.tug.tex.dvi</string>
            <key>UTTypeDescription</key>
            <string>TeX DVI Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.content</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>dvi</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>application/x-dvi</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>org.tug.xetex.xdv</string>
            <key>UTTypeDescription</key>
            <string>XeTeX XDV Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.content</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>xdv</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>net.daringfireball.markdown</string>
            <key>UTTypeDescription</key>
            <string>Markdown Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
                <string>public.text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>md</string>
                    <string>markdown</string>
                    <string>mdown</string>
                    <string>mkd</string>
                    <string>mkdn</string>
                </array>
                <key>public.mime-type</key>
                <array>
                    <string>text/markdown</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Sign inside-out so extensions keep their sandbox entitlements and outer app covers PlugIns.
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --sign "$SIGN_IDENTITY" \
    --entitlements "$ROOT/Resources/macDVIThumbnail.entitlements" \
    --identifier local.macDVI.thumbnail \
    "$APPEX"
codesign --force --sign "$SIGN_IDENTITY" \
    --entitlements "$ROOT/Resources/macDVIThumbnail.entitlements" \
    --identifier local.macDVI.preview \
    "$PREVIEW_APPEX"
codesign --force --sign "$SIGN_IDENTITY" --identifier local.macDVI "$APP"
codesign --verify --deep --strict "$APP"

echo "Built and signed $APP"
