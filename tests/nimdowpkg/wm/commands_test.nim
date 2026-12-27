import
  nimtest,
  options,
  wm/commands

describe "Control names":

  it "ignores case, dashes and underscores":
    for name in ["goToTag", "go-to-tag", "gototag", "GO_TO_TAG"]:
      assert parseCommand(name) == some(wmcGoToTag), name
    assert parseCommand("go to tag").isNone
    assert parseCommand("").isNone

  it "reads back every dashed name":
    for command in WMCommand:
      assert parseCommand(command.dashedName) == some(command)
    assert wmcGoToTag.dashedName == "go-to-tag"
