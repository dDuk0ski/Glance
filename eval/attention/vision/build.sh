#!/bin/sh
# Builds ./vision_features (run from eval/attention). Shares its feature code with the app.
set -e
cd "$(dirname "$0")/.."
swiftc -O -swift-version 5 \
    vision/main.swift ../../Glance/attention/AttentionFeatures.swift \
    -o vision_features
echo "Built ./vision_features"
