# Scenarios: the scrolling layout. Sourced by run.sh (inner part) after lib.sh.
# They use the default key bindings, so the config has no [controls].

SCROLL_KEYS='"super+a" = { run = "alacritty --class e2e-a --title e2e-a -e sleep 3600" }
"super+d" = { run = "alacritty --class e2e-b --title e2e-b -e sleep 3600" }
"super+g" = { run = "alacritty --class e2e-c --title e2e-c -e sleep 3600" }'

# scroll_config <settings>: tag 4 of every monitor scrolls.
scroll_config() {
  printf '%s\n' '[settings]' 'loggingEnabled = true' "$1" '[keys]' "$SCROLL_KEYS" \
    '[monitors.default.tags]' '4.layout = "scrolling"' > "$E2E_CONFIG"
  "$NIMDOW" --reload-config
}

# Columns as "a|b,c": top to bottom with a comma, left to right with a bar.
COLS='([M.columns[] | map(ltrimstr("e2e-")) | join(",")] | join("|"))'

three_columns() {
  key super+4
  expect "tag 4 scrolls" 'M.selectedTags == [4] and M.layout == "scrolling"'
  spawn_key super+a e2e-a 1
  expect "half of the width" "app(\"e2e-a\") | .width + 2 == ($WIDTH - 36) / 2 and .x == 12"
  spawn_key super+d e2e-b 1
  spawn_key super+g e2e-c 1
  expect "three columns" "$COLS == \"a|b|c\""
}

scenario_scrolling() {
  begin scrolling
  scroll_config ""
  three_columns
  expect "scrolled to the new one, the others keep their size" \
    "F.app_id == \"e2e-c\" and ([C[].width] | unique | length) == 1
       and app(\"e2e-c\").x + app(\"e2e-c\").width + 2 == $WIDTH - 12"
  expect "it arrives there" '[C[] | .drawnX == .x] | all'
  expect "the first is out of view" 'app("e2e-a").offscreen and (app("e2e-b").offscreen | not)'
  shot scrolling
  key super+k
  key super+ctrl+Left
  expect "the focus scrolls back" 'F.app_id == "e2e-a" and F.x == 12 and app("e2e-c").offscreen and (F.offscreen | not)'
  key super+ctrl+Left
  sleep 0.2
  expect "and stops at the end" 'F.app_id == "e2e-a"'
  # Slow enough to be seen on its way.
  scroll_config "animationDuration = 1000"
  key super+j
  key super+j
  expect "it glides" 'F.app_id == "e2e-c" and ([C[] | .drawnX != .x] | any)'
  expect "and arrives" '[C[] | .drawnX == .x] | all'
  scroll_config ""
  key super+j
  expect "after the last comes the first" 'F.app_id == "e2e-a" and F.x == 12'
  key super+ctrl+shift+Right
  expect "columns move" "$COLS == \"b|a|c\" and F.app_id == \"e2e-a\""
  key super+bracketright
  expect "a window joins the next column" "$COLS == \"b|c,a\""
  expect "and shares its height" '(app("e2e-c") | .y + .height) < app("e2e-a").y and app("e2e-c").x == F.x'
  key super+ctrl+Up
  expect "focus up" 'F.app_id == "e2e-c"'
  key super+ctrl+shift+Down
  expect "move down" "$COLS == \"b|a,c\""
  shot scrollingStacked
  key super+bracketleft
  expect "and leaves it" "$COLS == \"b|c|a\""
  key super+v
  expect "the next width" "F.width + 2 == ((($WIDTH - 12) * 0.67) | floor) - 12"
  key super+m
  expect "full width" "F.width + 2 == $WIDTH - 24 and F.x == 12"
  key super+m
  key super+v
  expect "the narrowest" "F.width + 2 == ((($WIDTH - 12) * 0.33) | floor) - 12"
  local w; w="$(q F.width)"
  key super+l
  expect "wider by a step" "F.width == $w + 10"
  key super+shift+c
  expect "centered" "((F.x + F.x + F.width + 2 - $WIDTH) | fabs) <= 1"
  key super+f
  expect "fullscreen" 'F.fullscreen'
  key super+f
  expect "and back in its column" "(F.fullscreen | not) and $COLS == \"b|c|a\""
  key super+f
  expect "covers the output" "F.fillsScreen and F.reportedWidth == $WIDTH and F.reportedHeight == $HEIGHT"
  key super+ctrl+Left
  expect "the focus leaves a fullscreen window" \
    'F.app_id == "e2e-b" and (F.offscreen | not) and (app("e2e-c") | .fullscreen and (.fillsScreen | not))'
  expect "which is in its column" \
    "app(\"e2e-c\") | .width + 2 == $WIDTH - 24 and .reportedWidth == .width and .drawnX == .x"
  shot scrollingFullscreen
  key super+j
  expect "and fullscreen again with the focus" \
    "F.app_id == \"e2e-c\" and F.fillsScreen and F.reportedWidth == $WIDTH and F.reportedHeight == $HEIGHT"
  key super+f
  expect "left fullscreen" "(F.fullscreen | not) and F.width == $w + 10 and $COLS == \"b|c|a\""
  key super+space
  expect "floating" "F.floating and $COLS == \"b|a\""
  key super+space
  key super+t
  expect "the other layout" 'M.layout == "master" and ([C[].offscreen] | any | not) and ([C[].clipped] | any | not)'
  key super+t
  expect "and back" 'M.layout == "scrolling" and (M.columns | length) == 3'
  key super+1
  expect "tag 1 has the other layout" 'M.layout == "master"'
  key super+4
  key super+shift+q
  expect "closing one" 'n == 2 and (M.columns | length) == 2 and (F.offscreen | not)'
}

scenario_scrollingMouse() {
  begin scrollingMouse
  scroll_config "animationDuration = 0"
  three_columns
  key super+ctrl+Left
  key super+ctrl+Left
  expect "at the start" 'F.app_id == "e2e-a" and F.x == 12'
  "$INPUT" move 200 200
  "$INPUT" drag super right 200 200 260 200
  expect "resizing with the mouse resizes the column" \
    "(F.floating | not) and F.width + 2 == ($WIDTH - 36) / 2 + 60"
  local x; x="$((WIDTH / 2))"
  "$INPUT" move "$x" $((BAR / 2))
  "$INPUT" scroll down
  expect "the wheel over the title moves along" 'F.app_id == "e2e-b"'
}

# Two monitors: a window that sticks out must not show on the other one.
scenario_scrollingClip() {
  begin scrollingClip
  scroll_config ""
  [ "$(q '.monitors[0].selected')" = true ] || key super+comma
  key super+4
  spawn_key super+a e2e-a 1
  key super+v
  spawn_key super+d e2e-b 1
  key super+v
  expect "both are wide" "[C[].width > $WIDTH / 2] | all"
  key super+ctrl+Left
  expect "the second is cut off" 'F.app_id == "e2e-a" and app("e2e-b").clipped and (F.clipped | not) and app("e2e-b").drawnX == app("e2e-b").x'
  sleep 0.3
  shot scrollingClip
  # The next monitor is empty: one colour along its left edge.
  check "nothing on the other monitor" [ "$(grim -g "$WIDTH,$((HEIGHT / 3)) 60x100" -t ppm - | tail -c +15 | od -An -v -tx1 -w3 | sort -u | wc -l)" = 1 ]
}
