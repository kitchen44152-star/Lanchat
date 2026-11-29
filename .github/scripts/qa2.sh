#!/bin/bash
# Lanchat emulator QA, two devices (Alpha=5554, Bravo=5556).
# Artifact under test: debug APK built from the checked-out commit (sha and apk hashes printed below).
# Cases: QR show + safety-number verify, QR fixture import (instrumented), clear history then reopen,
# background relay on/off, call signaling. Receiver-side state is read from the app's Room DB and
# from dumpsys, not only from screenshots.
PKG=com.aistudio.lanchat.mshxqr
OUT=emu-qa-out; mkdir -p $OUT
S1=emulator-5554; S2=emulator-5556
export PATH=$PATH:$ANDROID_HOME/emulator:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin
PASS=0; FAIL=0; SKIP=0
pass(){ echo "RESULT PASS: $*" | tee -a $OUT/results.txt; PASS=$((PASS+1)); }
fail(){ echo "RESULT FAIL: $*" | tee -a $OUT/results.txt; FAIL=$((FAIL+1)); }
skip(){ echo "RESULT SKIP: $*" | tee -a $OUT/results.txt; SKIP=$((SKIP+1)); }
info(){ echo "INFO: $*" | tee -a $OUT/results.txt; }
say(){ echo "[$(date +%T)] $*"; }
U="timeout 120 python3 /tmp/ui2.py"

cp .github/scripts/ui2.py /tmp/ui2.py 2>/dev/null || true
[ -s /tmp/ui2.py ] || { echo "ui2.py missing"; exit 1; }

launch(){ adb -s $1 shell monkey -p $PKG -c android.intent.category.LAUNCHER 1 >/dev/null; sleep 4; }
nav(){ # serial tab -> bottom tab; a full-screen route hides the bar, so retry with Back
  local s=$1 tab=$2 tries=0
  while [ $tries -lt 3 ]; do
    launch $s
    if $U $s tapnav "$tab" >/dev/null 2>&1; then sleep 2; return 0; fi
    adb -s $s shell input keyevent 4; sleep 2
    tries=$((tries+1))
  done
  echo "NAVFAIL $s $tab"
  $U $s texts 2>/dev/null | head -12
  return 1
}

# Read receiver-side state straight out of the app database (debug APK is debuggable).
dbq() { # serial label sql
  local s=$1 name=$2 q=$3
  for ext in "" "-wal" "-shm"; do adb -s $s exec-out run-as $PKG cat databases/lanchat_mesh.db$ext > $OUT/db-$name$ext 2>/dev/null || true; done
  python3 - "$OUT/db-$name" "$q" <<'PY'
import sqlite3, sys
try:
    con = sqlite3.connect(sys.argv[1])
    for r in con.execute(sys.argv[2]).fetchall():
        print("|".join("" if v is None else str(v) for v in r))
except Exception as e:
    print("DBERR", e); sys.exit(1)
PY
}
relay_state() { adb -s $1 shell dumpsys activity services $PKG | grep -A8 MeshRelayService | grep -o "isForeground=[a-z]*" | head -1; }

echo "== artifact under test =="
git rev-parse HEAD | tee $OUT/artifact.txt
APK=app/build/outputs/apk/debug/app-debug.apk
TAPK=app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
[ -f "$APK" ] || APK=$(ls app/build/outputs/apk/debug/*.apk 2>/dev/null | head -1)
[ -f "$TAPK" ] || TAPK=$(ls app/build/outputs/apk/androidTest/debug/*.apk 2>/dev/null | head -1)
info "apk=$APK sha256=$(sha256sum "$APK" | cut -d' ' -f1)"
info "test apk=$TAPK sha256=$(sha256sum "$TAPK" | cut -d' ' -f1)"
{ echo "$APK"; sha256sum "$APK"; echo "$TAPK"; sha256sum "$TAPK"; } >> $OUT/artifact.txt
[ -f "$APK" ] || { echo "APK MISSING"; exit 1; }

echo "[$(date +%T)] sdk setup"
yes | sdkmanager --licenses > $OUT/lic.log 2>&1
timeout 600 sdkmanager "emulator" "platform-tools" "system-images;android-34;google_apis;x86_64" > $OUT/sdk.log 2>&1; echo "sdkmanager rc=$?"
echo "[$(date +%T)] create avds"
export ANDROID_AVD_HOME=$HOME/.android/avd; mkdir -p $ANDROID_AVD_HOME
for n in a b; do echo no | avdmanager create avd -n emu$n -k "system-images;android-34;google_apis;x86_64" -d pixel_6 --force > $OUT/avd-$n.log 2>&1; done
emulator -list-avds | tee -a $OUT/avd.log
emulator -list-avds | grep -q emua || { echo "AVD CREATION FAILED"; exit 1; }
nohup emulator -avd emua -port 5554 -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect -no-snapshot -accel on -memory 1792 -cores 2 > $OUT/emua.log 2>&1 &
nohup emulator -avd emub -port 5556 -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect -no-snapshot -accel on -memory 1792 -cores 2 > $OUT/emub.log 2>&1 &
for s in $S1 $S2; do
  say "waiting for $s"
  timeout 300 adb -s $s wait-for-device; echo "wait rc=$?"
  for i in $(seq 1 72); do [ "$(timeout 10 adb -s $s shell getprop sys.boot_completed | tr -d '\r')" = 1 ] && break; sleep 5; done
  echo "$s booted: $(timeout 10 adb -s $s shell getprop sys.boot_completed)" | tee -a $OUT/boot.txt
  adb -s $s shell settings put global window_animation_scale 0
  adb -s $s shell settings put global transition_animation_scale 0
  adb -s $s shell settings put global animator_duration_scale 0
done
nproc | tee $OUT/host.txt; free -m | tee -a $OUT/host.txt
adb devices | tee -a $OUT/host.txt
if ! adb devices | grep -q "$S1.*device$"; then echo "EMULATOR 1 NOT RUNNING, abort"; exit 1; fi

say "installing"
for s in $S1 $S2; do
  adb -s $s install -r "$APK" | tee -a $OUT/install.txt
  for p in BLUETOOTH_SCAN BLUETOOTH_ADVERTISE BLUETOOTH_CONNECT NEARBY_WIFI_DEVICES CAMERA RECORD_AUDIO POST_NOTIFICATIONS ACCESS_FINE_LOCATION; do adb -s $s shell pm grant $PKG android.permission.$p; done
  adb -s $s shell svc wifi enable; adb -s $s shell svc bluetooth enable
  adb -s $s logcat -c
done
adb -s $S1 install -r "$TAPK" | tee -a $OUT/install.txt

# ---------- onboarding ----------
i=0
for s in $S1 $S2; do
  i=$((i+1)); NAME=$([ $i = 1 ] && echo Alpha || echo Bravo)
  launch $s; sleep 2
  $U $s tap "Display Name"; sleep 1
  $U $s type $NAME; sleep 1
  adb -s $s shell input keyevent 4; sleep 1
  $U $s tapmain "Initialize Mesh Identity"; sleep 8
  adb -s $s exec-out screencap -p > $OUT/$s-01-after-init.png
  $U $s texts > $OUT/$s-01-texts.txt
  $U $s exists "#Nearby Mesh" > $OUT/$s-01-mesh.txt
done
for s in $S1 $S2; do
  if grep -q YES $OUT/$s-01-mesh.txt; then pass "onboarding reached main UI on $s"; else fail "onboarding did not reach main UI on $s"; head -15 $OUT/$s-01-texts.txt; fi
done

# ---------- discovery ----------
say "discovery"
DISC=0
for i in $(seq 1 12); do
  PA=$(dbq $S1 alpha "SELECT count(*) FROM peers")
  PB=$(dbq $S2 bravo "SELECT count(*) FROM peers")
  echo "discovery attempt $i: Alpha peers=$PA Bravo peers=$PB"
  if [ "${PA:-0}" -gt 0 ] 2>/dev/null && [ "${PB:-0}" -gt 0 ] 2>/dev/null; then DISC=1; break; fi
  if [ $((i % 3)) = 0 ]; then
    adb -s $S1 shell am force-stop $PKG; adb -s $S2 shell am force-stop $PKG
    launch $S1; launch $S2
  fi
  sleep 35
done
if [ "$DISC" = "1" ]; then
  pass "peers discovered on both devices (peer rows present)"
  sleep 20
  nav $S1 Contacts >/dev/null 2>&1
  nav $S2 Contacts >/dev/null 2>&1
  $U $S1 texts > $OUT/A-02-contacts.txt
  $U $S2 texts > $OUT/B-02-contacts.txt
  adb -s $S1 exec-out screencap -p > $OUT/A-02-contacts.png
  grep -qi bravo $OUT/A-02-contacts.txt && pass "Alpha Contacts lists Bravo" || info "Alpha Contacts screen does not list Bravo yet"
  grep -qi alpha $OUT/B-02-contacts.txt && pass "Bravo Contacts lists Alpha" || info "Bravo Contacts screen does not list Alpha yet"
else
  fail "peers not discovered after ~8 minutes"
  adb -s $S1 shell dumpsys bluetooth_manager > $OUT/A-bt.txt; adb -s $S2 shell dumpsys bluetooth_manager > $OUT/B-bt.txt
  for s in $S1 $S2; do echo "--- $s mesh status ---"; $U $s texts 2>/dev/null | grep -iE "Scanning|Direct|Reachable|Mesh Error|Relay|Grant Radio" | head -5; done
  adb -s $S1 logcat -d | grep -iE "NearbyMediums|NearbyConnections|advertis" | tail -8
  adb -s $S2 logcat -d | grep -iE "NearbyMediums|NearbyConnections|advertis" | tail -8
fi

# ---------- baseline direct message ----------
if [ "$DISC" = "1" ]; then
  say "baseline direct message"
  nav $S1 Contacts
  $U $S1 tapdesc Message; sleep 3
  $U $S1 editbottom; sleep 1
  $U $S1 type "qa_baseline_1"; sleep 1
  $U $S1 tapdesc Send; sleep 8
  sleep 6
  nav $S2 Chats
  $U $S2 tapmain "Direct" 0; sleep 4
  $U $S2 texts > $OUT/B-03-recv.txt
  if grep -q qa_baseline_1 $OUT/B-03-recv.txt; then pass "baseline direct message Alpha->Bravo received"; else fail "baseline direct message not received on Bravo"; head -20 $OUT/B-03-recv.txt; fi
else
  skip "baseline direct message (no peer discovery)"
fi

# ---------- QR: show + scanner screen ----------
say "QR screens"
nav $S1 Contacts
$U $S1 tap "Scan or Show QR Code"; sleep 4
$U $S1 waittext "QR Identity" 12 > $OUT/A-04-wait.txt; cat $OUT/A-04-wait.txt
$U $S1 texts > $OUT/A-04-myqr.txt
adb -s $S1 exec-out screencap -p > $OUT/A-04-myqr.png
if grep -q "QR Identity & Verification" $OUT/A-04-myqr.txt && grep -q "My QR & Code" $OUT/A-04-myqr.txt; then
  pass "QR screen opened on the My QR tab"
  grep -q "Node " $OUT/A-04-myqr.txt && pass "My QR tab shows the node id" || fail "My QR tab does not show the node id"
else
  fail "QR screen did not open"; head -20 $OUT/A-04-myqr.txt
fi
$U $S1 tap "Scan Peer QR"; sleep 8
$U $S1 texts > $OUT/A-05-scanner.txt
adb -s $S1 exec-out screencap -p > $OUT/A-05-scanner.png
CAM=$(adb -s $S1 shell dumpsys media.camera | grep -c $PKG)
info "camera clients matching app package: $CAM"
if [ "${CAM:-0}" -gt 0 ]; then pass "scanner tab opened the camera (media.camera shows the app)"; else fail "scanner tab did not open the camera"; fi
if [ -s $OUT/A-05-scanner.txt ] && [ $(wc -l < $OUT/A-05-scanner.txt) -gt 3 ]; then
  if grep -q "Align a peer" $OUT/A-05-scanner.txt; then pass "scanner tab shows the camera scan prompt"; else fail "scanner tab prompt missing"; head -20 $OUT/A-05-scanner.txt; fi
  grep -q "Grant Camera Permission" $OUT/A-05-scanner.txt && fail "scanner tab still asking for camera permission" || pass "scanner tab has camera permission"
else
  info "scanner UI dump empty (camera preview surface); relied on media.camera and screenshot"
fi
adb -s $S1 shell input keyevent 4; sleep 2

# ---------- safety numbers on both devices ----------
if [ "$DISC" = "1" ]; then
  say "safety numbers"
  nav $S1 Contacts
  $U $S1 tapdesc Verify; sleep 3
  $U $S1 texts > $OUT/A-06-safety.txt
  adb -s $S1 exec-out screencap -p > $OUT/A-06-safety.png
  adb -s $S1 shell input keyevent 4; sleep 2
  nav $S2 Contacts
  $U $S2 tapdesc Verify; sleep 3
  $U $S2 texts > $OUT/B-06-safety.txt
  adb -s $S2 exec-out screencap -p > $OUT/B-06-safety.png
  SN1=$(grep -oE '[0-9]{5}( [0-9]{5}){5}' $OUT/A-06-safety.txt | head -1)
  SN2=$(grep -oE '[0-9]{5}( [0-9]{5}){5}' $OUT/B-06-safety.txt | head -1)
  info "safety number Alpha->Bravo: [$SN1]"
  info "safety number Bravo->Alpha: [$SN2]"
  if [ -n "$SN1" ] && [ "$SN1" = "$SN2" ]; then pass "safety numbers match on both devices"; else fail "safety numbers missing or different"; fi
else
  skip "safety number comparison (no peer discovery)"
fi

# ---------- clear history then reopen ----------
say "create local history in the broadcast channel"
nav $S1 Chats
$U $S1 tapmain "#Nearby Mesh"; sleep 3
$U $S1 editbottom; sleep 1
$U $S1 type "broadcast_local_1"; sleep 1
$U $S1 tapdesc Send; sleep 5
$U $S1 texts > $OUT/A-07-broadcast-sent.txt
M=$(dbq $S1 alpha "SELECT count(*) FROM messages")
info "Alpha messages before clear: $M"
[ "$M" != "0" ] && pass "local history created before clear" || fail "could not create local history before clear"

say "clear history"
nav $S1 Settings
FOUNDCLEAR=0
for i in 1 2 3 4; do
  if $U $S1 exists "Clear Local Chats" >/dev/null 2>&1; then FOUNDCLEAR=1; break; fi
  $U $S1 scroll 1
done
$U $S1 texts > $OUT/A-08-settings-scrolled.txt
if [ "$FOUNDCLEAR" = "1" ]; then pass "clear-history control visible in Settings"; else fail "clear-history control not found in Settings"; head -25 $OUT/A-08-settings-scrolled.txt; fi
$U $S1 tapmain "Clear Local Chats"; sleep 2
$U $S1 texts > $OUT/A-09-clear-dialog.txt
if grep -q "Clear all local history" $OUT/A-09-clear-dialog.txt; then pass "clear-history confirm dialog shown"; else fail "clear-history confirm dialog missing"; head -20 $OUT/A-09-clear-dialog.txt; fi
adb -s $S1 exec-out screencap -p > $OUT/A-09-clear-dialog.png
$U $S1 tapexact "Clear"; sleep 5
nav $S1 Chats
$U $S1 texts > $OUT/A-10-chats-after-clear.txt
adb -s $S1 exec-out screencap -p > $OUT/A-10-chats-after-clear.png
if grep -q "broadcast_local_1" $OUT/A-10-chats-after-clear.txt; then fail "cleared message still visible in Chats"; else pass "cleared message gone from Chats"; fi
if grep -q "#Nearby Mesh" $OUT/A-10-chats-after-clear.txt; then pass "broadcast channel still listed after clear"; else fail "broadcast channel missing after clear"; fi
M=$(dbq $S1 alpha "SELECT count(*) FROM messages")
CN=$(dbq $S1 alpha "SELECT count(*) FROM conversations")
CID=$(dbq $S1 alpha "SELECT conversationId FROM conversations")
info "Alpha after clear: messages=$M conversations=$CN [$CID]"
[ "$M" = "0" ] && pass "Alpha messages table empty after clear" || fail "Alpha messages remain after clear ($M)"
{ [ "$CN" = "1" ] && [ "$CID" = "BROADCAST_GLOBAL" ]; } && pass "Alpha keeps only the broadcast conversation" || fail "Alpha conversations after clear: count=$CN [$CID]"

say "reopen after clear"
adb -s $S1 shell am force-stop $PKG; sleep 2
nav $S1 Chats
$U $S1 texts > $OUT/A-11-reopen.txt
adb -s $S1 exec-out screencap -p > $OUT/A-11-reopen.png
if grep -q "broadcast_local_1" $OUT/A-11-reopen.txt; then fail "cleared history came back after relaunch"; else pass "cleared history stays empty after relaunch"; fi
M2=$(dbq $S1 alpha "SELECT count(*) FROM messages")
[ "$M2" = "0" ] && pass "messages still empty after relaunch" || fail "messages returned after relaunch ($M2)"

# ---------- background relay on/off ----------
say "relay on state"
nav $S1 Settings
RS=$(relay_state $S1); info "relay service state at start: [$RS]"
[ "$RS" = "isForeground=true" ] && pass "relay foreground service running at start" || fail "relay foreground service not running at start ($RS)"
adb -s $S1 shell dumpsys notification --noredact > $OUT/A-12-notif-on.txt
grep -q lanchat_mesh_relay $OUT/A-12-notif-on.txt && pass "relay notification channel active" || fail "relay notification missing"

if [ "$DISC" = "1" ]; then
  say "background delivery with relay on"
  adb -s $S1 shell input keyevent 3; sleep 3
  nav $S2 Chats
  $U $S2 tapmain "Direct" 0; sleep 3
  $U $S2 editbottom; sleep 1
  $U $S2 type "bg_relay_1"; sleep 1
  $U $S2 tapdesc Send; sleep 30
  M=$(dbq $S1 alpha "SELECT count(*) FROM messages WHERE bodyText LIKE '%bg_relay_1%'")
  [ "$M" = "1" ] && pass "message delivered to Alpha in background, relay on" || fail "background delivery failed with relay on (rows=$M)"
else
  skip "background delivery with relay on (no peer discovery)"
fi

say "relay off"
nav $S1 Settings
$U $S1 toggle 0 > $OUT/A-13-toggle-off.txt; cat $OUT/A-13-toggle-off.txt
sleep 5
RS=$(relay_state $S1); info "relay service state after off: [$RS]"
[ -z "$RS" ] && pass "relay service stopped after switch off" || fail "relay service still foreground after switch off ($RS)"
adb -s $S1 shell dumpsys notification --noredact > $OUT/A-13-notif-off.txt
grep -q lanchat_mesh_relay $OUT/A-13-notif-off.txt && info "relay notification still present after off" || pass "relay notification removed after switch off"
adb -s $S1 exec-out screencap -p > $OUT/A-13-settings-off.png

if [ "$DISC" = "1" ]; then
  say "foreground delivery with relay off"
  nav $S1 Chats
  nav $S2 Chats
  $U $S2 tapmain "Direct" 0; sleep 3
  $U $S2 editbottom; sleep 1
  $U $S2 type "fg_after_off_1"; sleep 1
  $U $S2 tapdesc Send; sleep 25
  M=$(dbq $S1 alpha "SELECT count(*) FROM messages WHERE bodyText LIKE '%fg_after_off_1%'")
  [ "$M" = "1" ] && pass "foreground-only mesh still delivers with relay off" || fail "mesh stopped delivering after relay off (rows=$M)"
else
  skip "foreground delivery with relay off (no peer discovery)"
fi

say "relay back on"
nav $S1 Settings
$U $S1 toggle 0 > $OUT/A-14-toggle-on.txt; cat $OUT/A-14-toggle-on.txt
sleep 5
RS=$(relay_state $S1); info "relay service state after on: [$RS]"
[ "$RS" = "isForeground=true" ] && pass "relay service running again after switch on" || fail "relay service did not restart ($RS)"

# ---------- call signaling (audio not verifiable on headless emulator) ----------
if [ "$DISC" = "1" ]; then
  say "call signaling"
  nav $S1 Contacts
  $U $S1 tapdesc Call; sleep 3
  adb -s $S1 exec-out screencap -p > $OUT/A-15-call-outgoing.png
  $U $S1 texts > $OUT/A-15-call-outgoing.txt
  $U $S2 waittext "Incoming mesh voice call" 45 > $OUT/B-15-incoming.txt; cat $OUT/B-15-incoming.txt
  adb -s $S2 exec-out screencap -p > $OUT/B-15-incoming.png
  grep -q FOUND $OUT/B-15-incoming.txt && pass "Bravo shows incoming call overlay" || fail "Bravo never showed incoming call overlay"
  $U $S2 tapmain "Accept"; sleep 8
  $U $S1 texts > $OUT/A-16-in-call.txt
  $U $S2 texts > $OUT/B-16-in-call.txt
  adb -s $S1 exec-out screencap -p > $OUT/A-16-in-call.png
  adb -s $S2 exec-out screencap -p > $OUT/B-16-in-call.png
  grep -qiE "Live|Establishing audio|Call" $OUT/A-16-in-call.txt && pass "caller shows call state after accept" || fail "caller shows no call state after accept"
  $U $S1 tapexact "End Call"; sleep 5
  $U $S2 texts > $OUT/B-17-ended.txt
  adb -s $S2 exec-out screencap -p > $OUT/B-17-ended.png
  grep -qiE "Call ended|Chats|Contacts" $OUT/B-17-ended.txt && pass "call ended and overlay cleared on Bravo" || fail "Bravo stuck in call overlay after end"
else
  skip "call signaling (no peer discovery)"
fi
info "call audio not verified: headless emulator runs with -no-audio (no mic/speaker devices)"

# ---------- QR import with fixture payload (instrumented, on device) ----------
say "instrumented QR import"
timeout 240 adb -s $S1 shell am instrument -w -e class com.example.QrImportInstrumentedTest $PKG.test/androidx.test.runner.AndroidJUnitRunner > $OUT/instrumented.txt 2>&1
tail -20 $OUT/instrumented.txt
grep -q "^OK (" $OUT/instrumented.txt && pass "QR fixture import + tamper rejection + safety-number symmetry (instrumented)" || fail "instrumented QR tests failed"

# ---------- collect ----------
for s in $S1 $S2; do
  adb -s $s shell pidof $PKG | tee -a $OUT/pids.txt
  adb -s $s logcat -d > $OUT/$s-logcat.txt
  adb -s $s logcat -d -b crash > $OUT/$s-crash.txt
  adb -s $s exec-out screencap -p > $OUT/$s-final.png
done
dbq $S1 alpha "SELECT nodeId||':'||displayName||':'||trustStatus FROM peers" > $OUT/alpha-peers.txt
cat $OUT/alpha-peers.txt
echo "== summary: PASS=$PASS FAIL=$FAIL SKIP=$SKIP ==" | tee -a $OUT/results.txt
[ "$FAIL" = "0" ] || exit 1
[ "$SKIP" = "0" ] || { echo "cases skipped: a case could not run"; exit 1; }
echo done
