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
