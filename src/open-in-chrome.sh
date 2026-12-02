#!/bin/bash
# Fallback window when the native shell could not be built (no Xcode Command Line Tools):
# opens the page as a Chrome app window (no tabs, no address bar).
open -na "Google Chrome" --args --app="file://$HOME/.worktracker/index.html" --window-size=480,780
