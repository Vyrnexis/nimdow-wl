# Scenarios: command replies, key repeat, config problems, crash restart and
# outputs that go and return. Sourced by run.sh (inner part) after lib.sh.

# reload_with <TOML text>: reloads the config with the text appended ("": as it was).
reload_with() {
  { cat "$ROOT/tests/e2e/config.toml"; printf '\n%s\n' "$1"; } > "$E2E_CONFIG"
  "$NIMDOW" --reload-config
}

check() {  # check <description> <command...>
  local desc="$1"
  shift
  "$@" || { FAILED=1; DETAIL="$DETAIL [$desc]"; }
}

scenario_commands() {
  begin commands
  check "a valid command succeeds" "$NIMDOW" --go-to-tag 3
  expect "it ran" 'M.selectedTags == [3]'
  local err
  err="$("$NIMDOW" gototag 99 2>&1 >/dev/null)"
  check "a bad tag exits with 1" [ $? = 1 ]
  check "a bad tag is explained" [ -n "$err" ]
  "$NIMDOW" --no-such-command >/dev/null 2>&1
  check "an unknown command exits with 1" [ $? = 1 ]
  check "--dumpState without a file prints the state" \
    sh -c "'$NIMDOW' --dumpState | jq -e '.monitors | length >= 1' >/dev/null"
  WAYLAND_DISPLAY=wayland-other "$NIMDOW" gototag 1 >/dev/null 2>&1
  check "another display's client does not reach this instance" [ $? = 1 ]
  expect "tag unchanged" 'M.selectedTags == [3]'
}

scenario_subscribe() {
  begin subscribe
  local out="$OUT/subscribe.jsonl" pid lines
  "$NIMDOW" --subscribe > "$out" &
  pid=$!
  last_is() { tail -n 1 "$out" | jq -e "$JQDEFS $1" >/dev/null 2>&1; }
  check "the state comes at once" wait_until 2 last_is 'M.selectedTags == [1]'
  key super+3
  check "a change of the tag is printed" wait_until 2 last_is 'M.selectedTags == [3]'
  spawn_key super+Return e2e-term 1
  check "and a new window" wait_until 2 last_is 'F.app_id == "e2e-term"'
  "$NIMDOW" --status "subscribed"
  check "and the status text" wait_until 2 last_is '.status == "subscribed"'
  "$NIMDOW" --status ""
  sleep 0.5
  lines=$(wc -l < "$out")
  "$NIMDOW" --dumpState >/dev/null
  sleep 0.5
  check "nothing is printed without a change" [ "$(wc -l < "$out")" = "$lines" ]
  check "each line differs from the one before" [ "$(uniq "$out" | wc -l)" = "$lines" ]

  # A reader that stands still must hold up neither nimdow-wl nor the others.
  "$NIMDOW" --subscribe > "$OUT/subscribe-stopped.jsonl" &
  local stopped=$! i
  sleep 0.3
  kill -STOP "$stopped"
  for i in $(seq 1 60); do "$NIMDOW" --status "$(printf '%08000d' "$i")"; sleep 0.06; done
  "$NIMDOW" --status "last"
  check "the others get everything" wait_until 2 last_is '.status == "last"'
  kill -CONT "$stopped"
  check "it catches up with the newest" wait_until 3 \
    sh -c "tail -n 1 '$OUT/subscribe-stopped.jsonl' | jq -e '.status == \"last\"' >/dev/null 2>&1"
  check "all its lines are whole" sh -c "jq -e .monitors '$OUT/subscribe-stopped.jsonl' >/dev/null"
  kill "$stopped"
  "$NIMDOW" --status ""

  # The client goes with the reader of its output, without waiting for a change.
  check "it ends with its reader" timeout 3 sh -c "'$NIMDOW' --subscribe | head -n 1 >/dev/null"
  kill -SEGV "$NIMDOW_PID"
  wait "$pid"
  check "it exits with 1 when nimdow-wl ends" [ $? = 1 ]
  expect "nimdow-wl is back" '.monitors | length >= 1'
}

# Clients that send their command slowly, or never finish it.
scenario_slowClients() {
  begin slowClients
  local sock; sock="$(echo "$E2E_RT"/nimdow-wl/ipc-socket.*)"
  # slow_client <first part> <seconds> <second part>: prints the reply.
  slow_client() {
    python3 - "$sock" "$@" <<'END'
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
s.sendall(sys.argv[2].encode())
time.sleep(float(sys.argv[3]))
if len(sys.argv) > 4:
    s.sendall(sys.argv[4].encode())
    s.shutdown(socket.SHUT_WR)
reply = b""
while part := s.recv(4096):
    reply += part
print(reply.decode())
END
  }
  slow_client "nimdow-ipc goto" 0 > "$OUT/stuck.txt" &
  local stuck=$!
  slow_client "nimdow-ipc goto" 1 "tag 4" > "$OUT/slow.txt" &
  local slow=$! start=$EPOCHREALTIME i
  sleep 0.3
  for i in 1 2 3 4 5; do check "others are served meanwhile" "$NIMDOW" --go-to-tag 2; done
  check "without a delay" awk "BEGIN { exit !($EPOCHREALTIME - $start < 0.9) }"
  expect "the slow command did not run yet" 'M.selectedTags == [2]'
  wait "$slow"
  check "the slow command succeeds" grep -q '^nimdow-reply ok' "$OUT/slow.txt"
  expect "it ran" 'M.selectedTags == [4]'
  wait "$stuck"
  check "one that never ends is refused" grep -q 'did not arrive in time' "$OUT/stuck.txt"
}

scenario_keyRepeat() {
  begin keyRepeat
  spawn_key super+Return e2e-term 1
  key super+space
  expect "floating" 'F.floating'
  local x; x="$(q 'F.x')"
  key super+control+h
  expect "a tap moves one step" "F.x == $x - 40"
  # 30 per second after 400 ms, until the left limit.
  "$INPUT" hold super+control+h 900
  expect "a held key repeats" "F.x < $x - 200"
  local after; after="$(q 'F.x')"
  sleep 0.5
  expect "released: it stops" "F.x == $after"
  # Not a repeating control.
  "$INPUT" hold super+Right 900
  expect "tag 2, not further" 'M.selectedTags == [2]'
}

scenario_configProblems() {
  begin configProblems
  reload_with '[input.touchpad]
  tpa = true
  accelSpeed = 7' 2> "$OUT/reload.txt"
  check "the reload reports the problems" grep -q tpa "$OUT/reload.txt"
  expect "the panel lists them" '.overlayVisible and (.configProblems | length) == 2'
  sleep 0.5
  shot configProblems
  key Escape
  expect "Escape closes the panel" '.overlayVisible == false'
  reload_with ""
  expect "a good config clears them" '.overlayVisible == false and .configProblems == []'
}

scenario_focusFollowsMouse() {
  begin focusFollowsMouse
  sed 's/^\[settings\]/&\n  focusFollowsMouse = true/' "$ROOT/tests/e2e/config.toml" > "$E2E_CONFIG"
  "$NIMDOW" --reload-config
  spawn_key super+Return e2e-term 1
  spawn_key super+i e2e-browser 1
  sleep 0.5
  local x y
  read -r x y <<<"$(center_of e2e-term)"
  "$INPUT" move "$x" "$y"
  expect "the window under the pointer is focused" 'F.app_id == "e2e-term"'
  read -r x y <<<"$(center_of e2e-browser)"
  "$INPUT" move "$x" "$y"
  expect "and the other one" 'F.app_id == "e2e-browser"'
  key super+k
  expect "the keyboard still moves the focus" 'F.app_id == "e2e-term"'
  reload_with ""
}

# The [keys] table, and a reload when the file is saved.
scenario_keysTable() {
  begin keysTable
  printf '%s\n' '[settings]' 'loggingEnabled = true' '[keys]' '"super+F1" = "goToTag 5"' '"super+2" = "none"' \
    '"super+t" = { run = "alacritty --class e2e-term --title e2e-term -e sleep 3600" }' > "$E2E_CONFIG"
  sleep 0.6
  key super+F1
  expect "saving is enough, and a control takes an argument" 'M.selectedTags == [5]'
  key super+2
  key super+3
  expect "a default works" 'M.selectedTags == [3]'
  key super+2
  sleep 0.3
  expect "one that is turned off does not" 'M.selectedTags == [3]'
  spawn_key super+t e2e-term 1
  # As editors do: a new file takes the place of the old one.
  sed 's/goToTag 5/goToTag 6/; s/F1/F2/' "$E2E_CONFIG" > "$E2E_CONFIG.new"
  mv "$E2E_CONFIG.new" "$E2E_CONFIG"
  sleep 0.6
  key super+F2
  expect "a replaced file is noticed" 'M.selectedTags == [6]'
  echo '[keys' > "$E2E_CONFIG"
  expect "a broken file is reported" '.overlayVisible and (.configProblems | length) == 1'
  key Escape
  key super+3
  expect "and not applied" 'M.selectedTags == [3]'
  reload_with ""
  "$NIMDOW" --go-to-tag 1
  check "--check-config accepts a good file" "$NIMDOW" --check-config "$E2E_CONFIG"
}

# The status text without escape sequences and segment separators.
status_text() { q '.status' | sed 's/\x1b\[[0-9;]*m//g; s/\x1f//g'; }
status_is() { [ "$(status_text)" = "$1" ]; }

scenario_statusCommand() {
  begin statusCommand
  # (The kill pattern must not match this script: hence the odd sleep times.)
  reload_with '[status]
  command = "echo one; echo two; exec sleep 3601"'
  check "the last line is shown" wait_until 3 status_is two
  check "it runs" pgrep -xf 'sleep 3601'
  reload_with '[status]
  command = "echo again; exec sleep 3602"'
  check "a changed command replaces it" wait_until 3 status_is again
  check "the old one was ended" [ -z "$(pgrep -xf 'sleep 3601')" ]
  local pid; pid="$(pgrep -xf 'sleep 3602')"
  reload_with '[status]
  command = "echo again; exec sleep 3602"'
  check "an unchanged one keeps running" [ "$(pgrep -xf 'sleep 3602')" = "$pid" ]
  kill "$pid"
  check "it is started again" wait_until 4 pgrep -xf 'sleep 3602'
  reload_with '[status]
  command = "trap \"\" TERM; echo stubborn; exec 1>&-; while :; do sleep 3603; done"'
  check "one that ended its output is started again" wait_until 4 status_is stubborn
  sleep 4
  check "and does not pile up when it ignores SIGTERM" [ "$(pgrep -cf '^sh -c trap .*sleep 3603')" -le 1 ]
  local stubborn; stubborn="$(pgrep -f '^sh -c trap .*sleep 3603')"

  # The i3bar protocol; the program writes the click events it gets to a file.
  cat > "$E2E_RT/blocks.sh" <<'END'
echo '{"version":1,"click_events":true}'
echo '['
echo '[{"full_text":"left","name":"a"},{"full_text":"a wide block on the right","name":"b","instance":"i"}],'
while read -r line; do echo "$line" >> "$1"; done
END
  reload_with "[status]
  command = \"sh $E2E_RT/blocks.sh $E2E_RT/clicks\""
  check "blocks are shown" wait_until 3 status_is 'left | a wide block on the right '
  sleep 0.5
  shot statusCommand
  "$INPUT" move $((WIDTH - 60)) $((BAR / 2))
  "$INPUT" click left
  check "the click reaches the program" wait_until 3 grep -q '"button":1.*"name":"b","instance":"i"' "$E2E_RT/clicks"
  check "in the format of i3bar" [ "$(head -1 "$E2E_RT/clicks")" = '[' ]
  kill -SEGV "$NIMDOW_PID"
  expect "it is shown again after a crash" '.status | contains("left")'
  check "and runs only once" [ "$(pgrep -cxf "sh $E2E_RT/blocks.sh $E2E_RT/clicks")" = 1 ]
  reload_with ""
  check "without a command there is no text" wait_until 3 status_is ""
  # (The last one is only killed before a restart, which did not come.)
  [ -z "$stubborn" ] || kill -KILL -- $(printf -- '-%s ' $stubborn) 2>/dev/null
}

scenario_crashRestart() {
  begin crashRestart
  spawn_key super+Return e2e-term 1
  spawn_key super+i e2e-browser 1
  kill -SEGV "$NIMDOW_PID"
  check "the same process restarts" wait_until 5 grep -q 'crashed (fatal signal); restarting' "$OUT/nimdow-wl-$PHASE.log"
  expect "the windows are managed again" 'n == 2 and M.barVisible'
  check "same PID" kill -0 "$NIMDOW_PID"
  key super+2
  expect "the bindings work" 'M.selectedTags == [2]'
  key super+1
  expect "back" 'M.selectedTags == [1]'
}

# Two outputs; needs wlr-randr to turn one off and on.
scenario_outputReturn() {
  begin outputReturn
  if ! command -v wlr-randr >/dev/null; then
    echo "NOTE outputReturn: skipped, wlr-randr is not installed" >> "$RESULTS"
    return
  fi
  local M2='.monitors[1]' name
  name="$(q "$M2.name")"
  check "monitors have names" [ -n "$name" -a "$name" != null ]
  [ "$(q "$M2.selected")" = true ] || key super+period
  expect "monitor 2 selected" "$M2.selected"
  key super+3
  spawn_key_on2 super+i
  key super+space
  expect "tag 3, floating" "$M2.selectedTags == [3] and $M2.clients[0].floating"
  local area; area="$(q "$M2.clients[0] | [.x, .y, .width, .height] | tostring")"
  wlr-randr --output "$name" --off
  expect "its window moves to the remaining monitor" \
    '(.monitors | length) == 1 and n == 1 and C[0].x < M.area.width'
  wlr-randr --output "$name" --on
  expect "the monitor returns with its tag, window and position" \
    "(.monitors | length) == 2 and $M2.name == \"$name\" and $M2.selectedTags == [3]
       and ($M2.clients | length) == 1 and ($M2.clients[0] | [.x, .y, .width, .height] | tostring) == \"$area\""
  "$NIMDOW" --go-to-tag 1
}

spawn_key_on2() {
  key "$1"
  expect "window on monitor 2" '(.monitors[1].clients | length) == 1'
}
