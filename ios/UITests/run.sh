#!/bin/bash
# Runs screen tests on a small iPhone, where a layout breaks first. They share a simulator and one start of Xcode, which alone takes 2 minutes.
# Each test starts the app as if it were new (see TestRun.swift). What fails runs once more on the same simulator, and then on one of its own.
# Needs the app built for testing in ScreensTest.xctestproducts. Run it from the ios folder: UITests/run.sh testVideo ...
# Several can run side by side on a strong Mac, each in its own copy of the ios folder and with its own CAMERA_LANE (0, 1, 2...).
export CAMERA_LANE=${CAMERA_LANE:-0}
# Xcode hands this one to the tests, without the first part of its name.
export TEST_RUNNER_CAMERA_LANE=$CAMERA_LANE
logs=/tmp/sunpier-$CAMERA_LANE
mkdir -p "$logs"
# The address of the pretend GX8.
ifconfig lo0 | grep -q 192.168.54.1 || sudo ifconfig lo0 alias 192.168.54.1
[ -x "$logs/venv/bin/python" ] || python3 -m venv "$logs/venv"
"$logs/venv/bin/pip" install -q pillow
xcrun simctl list runtimes
# macOS has no timeout command. Stops what takes longer than these seconds.
limited() { perl -e 'alarm shift; exec @ARGV' "$@"; }

# iOS 27 doesn't use the pretend App Store well, so buying is tested on iOS 26.2 (issue #49). Only the older Mac has it, see ios.yml.
buying=com.apple.CoreSimulator.SimRuntime.iOS-26-2
if ! xcrun simctl list runtimes | grep -q "$buying"; then
  all=("$@")
  set --
  for test in "${all[@]}"; do [ "$test" = testPro ] && echo "testPro runs on another Mac" || set -- "$@" "$test"; done
fi

# No script can unfold the iPhone Duo of the simulator. Instead, testReadmeDuo asks for a size in /tmp/duo-ask ("951x669 name", or "closed name")
# and gets a picture of each display, since Xcode's own only shows the closed one. The name in /tmp/duo-done is the answer.
unfold() {
  local ask size name last="" session="" screen
  rm -f /tmp/duo-ask /tmp/duo-done
  while sleep 0.5; do
    ask=$(cat /tmp/duo-ask 2> /dev/null)
    [ -z "$ask" ] || [ "$ask" = "$last" ] && continue
    last=$ask size=${ask% *} name=${ask#* }
    if [ "$size" = closed ]; then
      [ -n "$session" ] && kill -INT "$session" 2> /dev/null; session=""
      sleep 3
    else
      if ! limited 30 xcrun devicectl device appResize set --device "$1" --preferred-size "$size" > /dev/null 2>&1; then
        [ -n "$session" ] && kill -INT "$session" 2> /dev/null
        : > /tmp/session.log
        xcrun devicectl device appResize start --device "$1" --preferred-size "$size" >> /tmp/session.log 2>&1 &
        session=$!
        for try in $(seq 90); do
          grep -q "Session active" /tmp/session.log && break
          # Right after the phone starts, it isn't ready for it yet.
          if grep -q "not available on this device right now" /tmp/session.log && [ $((try % 10)) = 0 ]; then
            : > /tmp/session.log
            xcrun devicectl device appResize start --device "$1" --preferred-size "$size" >> /tmp/session.log 2>&1 &
            session=$!
          fi
          sleep 1
        done
        sed "s/^/$name: /" /tmp/session.log >> /tmp/unfold.log
        xcrun simctl io "$1" enumerate > "screenshots/testReadmeDuo/displays-$name.txt" 2>&1
      fi
      sleep 4
      for screen in $(xcrun simctl io "$1" enumerate 2> /dev/null | sed -n 's/.*Screen ID: //p' | sort -u); do
        limited 20 xcrun simctl io "$1" screenshot --display="$screen" "screenshots/testReadmeDuo/$name-display$screen.png" > /dev/null 2>&1
      done
    fi
    echo "$name" > /tmp/duo-done
  done
}

# Runs the named tests on a new simulator, in one go. Those that didn't pass end up in $failed.
run() {
  local name=$1 start=$SECONDS device photos="" fakes watcher unfolder limit
  [ $# -gt 1 ] && name=together
  echo "::group::$*"
  if [ "$name" = testPro ]; then
    device=$(xcrun simctl create "$name" "iPhone 13 mini" "$buying")
  elif [[ "$name" = testReadme* ]]; then
    # Pictures for the App Store, which wants the largest iPhone and makes the others from it.
    device=$(xcrun simctl create "$name" "${STORE_PHONE:-iPhone 17 Pro Max}")
  else
    device=$(xcrun simctl create "$name" "iPhone 13 mini")
  fi
  # A new simulator prepares Photos on first use, which can hold up its permission box for minutes.
  xcrun simctl bootstatus "$device" -b > /dev/null
  xcrun simctl launch "$device" com.apple.mobileslideshow
  sleep 10
  if [[ "$name" = testReadme* ]]; then
    # Left open, Photos puts a way back to itself in the status bar.
    xcrun simctl terminate "$device" com.apple.mobileslideshow
    xcrun simctl status_bar "$device" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
    # The simulator's own photos look better in pictures of the app than drawings do.
    photos=$(dirname "$(find ~/Library/Developer/CoreSimulator/Devices/"$device"/data/Media/DCIM -name '*.JPG' -print -quit)")
    ls "$photos"
  fi
  : > "$logs/fakes.log"
  PHOTOS=$photos "$logs/venv/bin/python" Tests/fake_cameras.py > "$logs/fakes.log" 2>&1 &
  fakes=$!
  for _ in $(seq 60); do grep -q ready "$logs/fakes.log" && break; sleep 1; done
  # Where the app is stuck, if it is: what each of its threads does, once a minute.
  mkdir -p "screenshots/$name"
  (n=0; while sleep 60; do n=$((n + 1)); sample "$(pgrep -f "Devices/$device/.*/Sunpier.app/Sunpier$" | head -1)" 1 -file "screenshots/$name/threads-$n.txt" > /dev/null 2>&1; done) &
  watcher=$!
  [ "$name" = testReadmeDuo ] && unfold "$device" & unfolder=$!
  echo "The simulator was ready after $((SECONDS - start)) s"
  walk() {
    rm -rf "$name.xcresult"
    # Xcode sometimes hangs for good. The longest test takes 10 minutes.
    local most=900; [ "$name" = testReadmeDuo ] && most=2100
    (sleep $((most + 300 + 600 * ($# - 1))); echo "$name hung and was stopped"; pkill -f "resultBundlePath $PWD/$name.xcresult") &
    limit=$!
    xcodebuild test-without-building -quiet -testProductsPath ScreensTest.xctestproducts \
      -destination "id=$device" -resultBundlePath "$PWD/$name.xcresult" \
      -test-timeouts-enabled YES -maximum-test-execution-time-allowance $most -default-test-execution-time-allowance $most \
      "${@/#/-only-testing:SunpierUITests/ScreensTest/}" > "$logs/$name.log" 2>&1
    # Not through a pipe: what a stopped Xcode leaves behind would keep that open, and this waiting.
    cat "$logs/$name.log"
    kill "$limit" 2> /dev/null
  }
  # Puts the tests that did not pass in $failed, and saves their pictures.
  judge() {
    : > "$logs/$name.json"
    # Without it, a stopped Xcode left nothing to read. Trying anyway once took 27 minutes.
    [ -f "$name.xcresult/Info.plist" ] && limited 300 xcrun xcresulttool get test-results tests --path "$name.xcresult" > "$logs/$name.json"
    failed=()
    for test in "$@"; do
      python3 UITests/passed.py "$logs/$name.json" "$test" || failed+=("$test")
      [ -f "$name.xcresult/Info.plist" ] && limited 300 xcrun xcresulttool export attachments --path "$name.xcresult" --output-path "screenshots/$test" --test-id "ScreensTest/$test()" > /dev/null
    done
  }
  walk "$@"
  # A busy simulator sometimes can't start any app at all. Only then a test gets a second chance here.
  grep -q "Simulator device failed to launch" "$logs/$name.log" && [ $# -eq 1 ] && echo "$name couldn't start, once more" && walk "$@"
  judge "$@"
  # A simulated finger sometimes gets lost, and a new simulator takes 5 minutes. When nothing passed, this one is broken.
  if [ $# -gt 1 ] && [ ${#failed[@]} -gt 0 ] && [ ${#failed[@]} -lt $# ]; then
    local still=() test
    for test in "${failed[@]}"; do
      echo "::warning::$test failed the first time and runs once more"
      mv "screenshots/$test" "screenshots/$test-first"
      name=$test
      walk "$test"
      judge "$test"
      still+=("${failed[@]}")
    done
    failed=("${still[@]}")
  fi
  if [ $# -eq 1 ] && [ ${#failed[@]} -gt 0 ]; then
    # What the app said, and what Photos complained about inside it.
    limited 120 xcrun simctl spawn "$device" log show --last 6m --info --style compact --predicate \
      'subsystem == "com.sunpier.app" OR (process == "Sunpier" AND subsystem CONTAINS "photo" AND messageType == error)' | tail -80 | sed 's/^/LOG /'
  fi
  [ "$name" = testLaunchTime ] && xcrun xcresulttool get test-results metrics --path "$name.xcresult"
  kill "$fakes" "$watcher" "$unfolder" 2> /dev/null; wait "$fakes" "$watcher" "$unfolder" 2> /dev/null
  pkill -f "appResize start"
  xcrun simctl delete "$device"
  cat "$logs/fakes.log" /tmp/unfold.log /tmp/duo-windows 2> /dev/null
  echo "::endgroup::"
  echo "$* took $((SECONDS - start)) s"
}

again=()
together=()
for test in "$@"; do
  # These need another iPhone or iOS, or measure time.
  case $test in
    testPro | testReadme* | testLaunchTime) run "$test"; again+=("${failed[@]}") ;;
    *) together+=("$test") ;;
  esac
done
if [ ${#together[@]} -gt 0 ]; then
  run "${together[@]}"
  # When nothing passed, the simulator itself was broken. A new one is far quicker than one for each test.
  [ ${#together[@]} -gt 1 ] && [ ${#failed[@]} -eq ${#together[@]} ] && echo "::warning::Nothing passed, so all start over" && run "${together[@]}"
  again+=("${failed[@]}")
fi

# What fails on a new simulator too is a real problem.
lost=()
for test in "${again[@]}"; do
  echo "::warning::$test failed again and gets a new simulator"
  mv "screenshots/$test" "screenshots/$test-before"
  run "$test"
  lost+=("${failed[@]}")
done

for test in "${lost[@]}"; do
  echo "error: $test failed"
  xcrun xcresulttool get test-results summary --path "$test.xcresult" | grep failureText | sed 's/^/error: /'
done
[ ${#lost[@]} -eq 0 ] && exit 0
for report in ~/Library/Logs/DiagnosticReports/Sunpier-*.ips; do
  [ -e "$report" ] || break
  python3 - "$report" <<'END'
import json, sys
report = json.loads(open(sys.argv[1]).read().split("\n", 1)[1])
print("CRASH", report.get("exception"), report.get("asi"))
thread = next(t for t in report["threads"] if t.get("triggered"))
for frame in thread["frames"][:25]:
    print("  CRASH", frame.get("symbol"), frame.get("sourceFile"), frame.get("sourceLine"))
END
done
exit 1
