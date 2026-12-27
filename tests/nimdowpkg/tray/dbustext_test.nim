import
  nimtest,
  strutils,
  tray/dbustext

describe "D-Bus name validation":

  it "accepts well-known and unique names":
    assert validBusName("org.kde.StatusNotifierWatcher")
    assert validBusName("org.kde.StatusNotifierHost-1234")
    assert validBusName("a.b_c-d.e9")
    assert validBusName(":1.2")
    assert validBusName(":1.234")
    assert validBusName("a." & "b".repeat(253))

  it "rejects malformed names":
    for name in ["", "org", ".org.kde", "org..kde", "org.kde.", "org.1kde", "1org.kde", "org.k de",
        "org/kde", ":", ":1", ":1..2", "a." & "b".repeat(254)]:
      assert not validBusName(name), name

  it "validates object paths":
    for path in ["/", "/a", "/StatusNotifierItem", "/org/_1/Menu"]:
      assert validObjectPath(path), path
    for path in ["", "a", "//", "/a/", "/a//b", "/a-b", "/a b", "a/b"]:
      assert not validObjectPath(path), path

describe "D-Bus label cleanup":

  it "replaces control characters but keeps newlines":
    assert cleanText("a\tb\r\x00c\x7Fd\xC2\x85e\nf") == "a b  c d e\nf"
    assert cleanText("caf\xC3\xA9 \xC2\xA0") == "caf\xC3\xA9 \xC2\xA0"

  it "cuts long text between characters":
    assert cleanText("x".repeat(MaxTextLen + 10)).len == MaxTextLen
    let cut = cleanText("x".repeat(MaxTextLen - 1) & "\xC3\xA9tail")
    assert cut == "x".repeat(MaxTextLen - 1)

describe "tooltip markup":

  it "removes tags and entities":
    assert plainText("<b>Bold</b> &amp; <i>it</i>") == "Bold & it"
    assert plainText("one<br/>two<p>three</p>four") == "one\ntwo\nthree\nfour"

  it "keeps a '<' that does not open a tag":
    assert plainText("CPU < 50%") == "CPU < 50%"
    assert plainText("CPU <50% and >10%") == "CPU <50% and >10%"
    assert plainText("a <b unclosed") == "a <b unclosed"
    assert plainText("x <y <b>z</b>") == "x <y z"
    assert plainText("trailing <") == "trailing <"
