import lists

export lists

iterator reverseNodes*[T](L: SomeLinkedList[T]): SomeLinkedNode[T] {.inline, closure.} =
  var it = L.tail
  while it != nil:
    yield it
    it = it.prev

proc swapValues*[T](a, b: DoublyLinkedNode[T]) =
  ## Swaps the values of the nodes (the nodes stay where they are in the list).
  swap(a.value, b.value)

