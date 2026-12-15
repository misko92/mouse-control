#!/bin/bash
cd "$(dirname "$0")"
pkill -x MouseAugment 2>/dev/null
pkill -x MouseControl 2>/dev/null
rm -f /tmp/MouseControl-battery.log
./build.sh > build.log 2>&1
code=$?
if [ $code -eq 0 ]; then
  open build/MouseControl.app
  sleep 9
  cp /tmp/MouseControl-battery.log battery.log 2>/dev/null || echo "no battery log" > battery.log
fi
echo "EXIT=$code" >> build.log
cat build.log
