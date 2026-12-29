#!/bin/zsh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
if [[ ! -f Artwork/AppIcon.icns ]]; then (cd Artwork && swift MakeIcon.swift); fi
out="卸载助手.app"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
plutil -lint Info.plist
swiftc -O -target "$(uname -m)-apple-macosx14.0" -o .build/UninstallHelper Sources/*.swift
cp Info.plist "$out/Contents/"
cp Artwork/AppIcon.icns "$out/Contents/Resources/"
mkdir -p "$out/Contents/Resources/Brands"
cp Artwork/Brands/* "$out/Contents/Resources/Brands/"
install -m 755 .build/UninstallHelper "$out/Contents/MacOS/"
codesign --force --sign - "$out"
codesign --verify --deep --strict "$out"
echo "$PWD/$out"
