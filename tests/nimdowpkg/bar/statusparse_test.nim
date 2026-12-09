import
  nimtest,
  unicode

# parseStatus is private: include the module to test it.
include bar/statusparse

proc parse(s: string): ParsedStatus =
  parseStatus(s)

describe "status parsing":

  it "groups characters of the same color into runs":
    let p = parse("ab\e[31mcd\e[0mef")
    assert p.runs.len == 3
    assert p.runs[0].text == "ab" and p.runs[0].fg == -1
    assert p.runs[1].text == "cd" and p.runs[1].fg == basicColors[1]
    assert p.runs[2].text == "ef" and p.runs[2].fg == -1
    assert p.runs[1].first == 2 and p.runs[1].count == 2
    assert p.runs[2].first == 4

  it "counts unit separators as characters of their own":
    let p = parse("ab\x1Fcd")
    assert p.runs.len == 3
    assert p.runs[1].isSeparator
    assert p.runs[1].first == 2
    assert p.runs[2].first == 3 and p.runs[2].text == "cd"

  it "counts multibyte characters once":
    let p = parse("é€\x1F\u{E0BA}x")
    assert p.runs[0].text == "é€" and p.runs[0].count == 2
    assert p.runs[1].first == 2
    assert p.runs[2].first == 3 and p.runs[2].count == 2
    assert p.runs[2].text.runeLen == 2

  it "reads 24 bit, 256 color and background colors":
    let p = parse("\e[38;2;104;157;106ma\e[48;5;196mb\e[49mc")
    assert p.runs[0].fg == 0x689d6a and p.runs[0].bg == -1
    assert p.runs[1].bg == extraColors[196]
    assert p.runs[2].bg == -1 and p.runs[2].fg == 0x689d6a

  it "ignores invalid sequences":
    let p = parse("\e[3x1mab\e[31;;mc")
    assert p.runs[0].fg == -1

  it "finds Powerline glyphs without a background":
    let p = parse("\u{E0BA}\e[42mx")
    assert p.probe == "\u{E0BA}"

  it "only treats ESC [ ... m as SGR":
    let p = parse("\e[31Aa\e[31mb")
    assert p.runs[0].text == "a" and p.runs[0].fg == -1
    assert p.runs[1].text == "b" and p.runs[1].fg == basicColors[1]

  it "does not swallow the character after a lone ESC":
    let p = parse("a\eBc")
    assert p.runs.len == 1 and p.runs[0].text == "aBc"

  it "ignores 24 bit colors with a component above 255":
    let p = parse("\e[38;2;300;0;0ma\e[38;2;1;2;3mb")
    assert p.runs[0].fg == -1
    assert p.runs[1].fg == 0x010203

  it "replaces NUL and other control characters, keeping ESC and the separator":
    assert sanitize("a\0b\x01c\x07d") == "a b c d"
    assert sanitize("a\0b", keepBell = true) == "a b"
    assert sanitize("a\x07b", keepBell = true) == "a\x07b"
    assert sanitize("a\e[31mb\x1Fc") == "a\e[31mb\x1Fc"
    assert sanitize("a\tb\nc\rd") == "a b c d"
    assert sanitize("plain é€") == "plain é€"

  it "drops OSC strings ended by BEL or ST":
    let p = parse("a\e]0;some title\ab\e]8;;http://x\e\\c")
    assert p.runs.len == 1 and p.runs[0].text == "abc"
    assert p.runs[0].count == 3
    let q = parse("x\e]0;unterminated")
    assert q.runs.len == 1 and q.runs[0].text == "x"

  it "reads a BEL outside of an OSC string as a space":
    let p = parse("a\ab")
    assert p.runs[0].text == "a b"

  it "drops two-byte escapes with intermediates":
    let p = parse("a\e(Bb\e)0c\e#8d")
    assert p.runs.len == 1 and p.runs[0].text == "abcd"
    # Without a final byte: only what is there is dropped.
    let q = parse("a\e(")
    assert q.runs[0].text == "a"
