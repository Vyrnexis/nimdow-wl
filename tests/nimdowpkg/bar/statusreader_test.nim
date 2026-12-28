import
  json,
  nimtest,
  options,
  strutils

import bar/statusreader

const header = "{\"version\":1,\"click_events\":true}\n[\n"

proc visible(status: string): string =
  ## Without the escape sequences.
  var i = 0
  while i < status.len:
    if status[i] == '\e':
      i = status.find('m', i)
    else:
      result.add status[i]
    inc i

describe "status command output":

  it "takes the last complete line of plain text":
    var r: StatusReader
    assert r.feed("one").isNone
    assert r.feed(" more\ntwo\r\nthr") == some("two")
    assert r.feed("ee\n") == some("three")
    assert not r.wantsClicks

  it "does not take text in braces for a header":
    var r: StatusReader
    assert r.feed("{ hello }\n") == some("{ hello }")
    assert r.feed("{\"a\": 1}\n") == some("{\"a\": 1}")

  it "reads many short lines at once":
    var r: StatusReader
    assert r.feed("\n\n\na\n\nb\nc") == some("b")
    assert r.feed(repeat("\n", 64 * 1024) & "d\ne") == some("d")
    assert r.feed("f\n") == some("ef")

  it "drops an endless line":
    var r: StatusReader
    for _ in 0 .. 10:
      discard r.feed(repeat('x', 64 * 1024))
    discard r.feed("\n")
    assert r.feed("ok\n") == some("ok")

  it "reads i3bar updates, however they are split":
    let stream = header & "[{\"full_text\":\"a]\\\"[\"}]\n,[{\"full_text\":\"b\"},\n{\"full_text\":\"c\"}]\n"
    var whole: StatusReader
    assert whole.feed(stream).get.visible == "b \x1F| c "
    var
      split: StatusReader
      seen: seq[string]
    for c in stream:
      let status = split.feed($c)
      if status.isSome:
        seen.add status.get.visible
    assert seen == @["a]\"[ ", "b \x1F| c "]

  it "translates colors, urgent blocks and separators":
    var r: StatusReader
    let status = r.feed(header & """[
      {"full_text":"a","color":"#ff8000","background":"#00000180","separator":false,"separator_block_width":0},
      {"full_text":"b","color":"red","separator":false},
      {"full_text":""},
      {"full_text":"c","urgent":true}]""").get
    assert status.startsWith("\e[38;2;255;128;0m\e[48;2;0;0;1ma\e[0m\x1Fb\e[0m \x1F\e[38;2;255;255;255m")
    assert status.visible == "a\x1Fb \x1Fc "

  it "removes markup, escape sequences and separators from the text of a block":
    var r: StatusReader
    assert r.feed(header & """[{"full_text":"<b>1 &lt; 2</b>","markup":"pango"},
      {"full_text":"<b>\u001b[31m\u001f"}]""").get.visible == "1 < 2 \x1F| <b> [31m  "

  it "survives broken updates and wrong types":
    var r: StatusReader
    assert r.feed(header & "[nonsense],\n").isNone
    assert r.feed("[1, null, {\"full_text\": 5}, {\"color\": 1, \"full_text\":\"x\"}],").get.visible == "x "
    assert r.feed("[],") == some("")

  it "names the clicked block":
    var r: StatusReader
    discard r.feed(header & """[{"full_text":""},{"full_text":"a","name":"n","instance":"i"},{"full_text":"b"}]""")
    assert r.wantsClicks
    let event = parseJson(r.clickMessage(0, BlockClick(button: 3, x: 7, relativeX: 2)))
    assert event["name"].getStr == "n" and event["instance"].getStr == "i"
    assert event["button"].getInt == 3 and event["x"].getInt == 7 and event["relative_x"].getInt == 2
    assert not parseJson(r.clickMessage(1, BlockClick())).hasKey("name")
    assert r.clickMessage(2, BlockClick()) == "" and r.clickMessage(-1, BlockClick()) == ""

  it "sends no clicks to programs that do not ask for them":
    var r: StatusReader
    discard r.feed("{\"version\":1}\n[[{\"full_text\":\"a\"}]")
    assert r.clickMessage(0, BlockClick()) == ""
