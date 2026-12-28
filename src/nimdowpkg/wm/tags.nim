const tagCount* = 9

type
  TagID* = 1..tagCount
  LayoutKind* = enum
    lkMaster = "master", lkScrolling = "scrolling"
  TagSetting* = ref object
    displayString*: string
    numMasterWindows*: Positive
    defaultMasterWidthPercentage*: int
    layout*: LayoutKind
    ## Width of new columns in the scrolling layout.
    columnWidthPercentage*: int

proc newTagSetting*(displayString: string, numMasterWindows: Positive, defaultMasterWidthPercentage :int): TagSetting =
  TagSetting(displayString: displayString, numMasterWindows: numMasterWindows, defaultMasterWidthPercentage: defaultMasterWidthPercentage, columnWidthPercentage: 50)

