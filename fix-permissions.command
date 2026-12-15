#!/bin/bash
# Clears stale Accessibility / Input Monitoring entries left by earlier builds, then relaunches.
cd "$(dirname "$0")"
pkill -x MouseControl 2>/dev/null
for svc in Accessibility ListenEvent PostEvent; do
  tccutil reset $svc com.lewis.MouseControl
  tccutil reset $svc com.lewis.MouseAugment
done
sleep 1
open build/MouseControl.app
echo "Done. Turn on MouseControl when macOS asks."
