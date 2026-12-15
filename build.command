#!/bin/bash
cd "$(dirname "$0")"
pkill -x MouseAugment 2>/dev/null
pkill -x MouseControl 2>/dev/null
./build.sh > build.log 2>&1
code=$?
echo "EXIT=$code" >> build.log
cat build.log
[ $code -eq 0 ] && open build/MouseControl.app
