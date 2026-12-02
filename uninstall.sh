#!/bin/bash
# Stops the background tracker and removes the app. Your data stays in ~/.worktracker.
launchctl bootout "gui/$(id -u)/com.worktracker.agent" 2>/dev/null
pkill -x WorkTracker 2>/dev/null
rm -f "$HOME/Library/LaunchAgents/com.worktracker.agent.plist"
rm -rf "$HOME/Applications/Work Tracker.app"
echo "Tracker and app removed. Your data is still in ~/.worktracker (delete the folder if you don't need it)."
