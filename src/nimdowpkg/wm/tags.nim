const tagCount* {.intdefine.} = 9  ## Tags per monitor; build with `-d:tagCount=4` for fewer.
static: doAssert tagCount in 1..9, "tagCount must be 1 to 9 (keys 1 to 9 select the tags)"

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

