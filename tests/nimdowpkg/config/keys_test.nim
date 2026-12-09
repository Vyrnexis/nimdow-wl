import
  nimtest,
  tables,
  config/keys

describe "Key names":

  it "maps upper and lower case letters to the same keysym":
    assert toKeysym("R") == toKeysym("r")
    assert toKeysym("r") != NoSymbol

  it "lowers the keysym of any cased letter, not only ASCII":
    assert toKeysym("Adiaeresis") == toKeysym("adiaeresis")
    assert toKeysym("Adiaeresis") != NoSymbol
    assert toKeysym("Cyrillic_A") == toKeysym("Cyrillic_a")
    assert toKeysym("Cyrillic_A") != NoSymbol
    assert toKeysym("1") != NoSymbol and toKeysym("1") != toKeysym("exclam")

  it "accepts key names in any case":
    assert toKeysym("return") == toKeysym("Return")
    assert toKeysym("Return") != NoSymbol

  it "rejects unknown names":
    assert toKeysym("NotAKey") == NoSymbol
    assert toKeysym("") == NoSymbol

  it "has the modifier names in lower case":
    assert ModifierTable.hasKey("super")
    assert not ModifierTable.hasKey("Super")
    assert not ModifierTable.hasKey("caps lock")
    assert not ModifierTable.hasKey("mod2")
