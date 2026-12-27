## A separate file from icons_test.nim: the icon base directories are read
## from the environment once per process.

import
  nimtest,
  os,
  tray/icons

describe "index.theme numbers":

  it "are clamped, so comparing directory sizes does not overflow":
    let
      data = getTempDir() / "nimdow-icons-theme-test"
      theme = data / "icons" / "nimdow-huge"
    createDir(theme / "a")
    createDir(theme / "b")
    defer: removeDir(data)
    let huge = $high(int)
    writeFile(theme / "index.theme", "[Icon Theme]\nDirectories=a,b\n" &
      "[a]\nSize=" & huge & "\nScale=" & huge & "\nThreshold=" & huge & "\n" &
      "[b]\nType=Scalable\nSize=16\nMinSize=" & $low(int) & "\nMaxSize=" & huge &
      "\nScale=" & huge & "\n")
    writeFile(theme / "b" / "nimdow-test-icon.png", "x")
    putEnv("XDG_DATA_HOME", data)
    setIconTheme("nimdow-huge")
    assert findIconFile("nimdow-test-icon", "", 22) == theme / "b" / "nimdow-test-icon.png"
