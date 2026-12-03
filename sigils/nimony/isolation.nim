## Ownership transfer for Nimony mailboxes. Checked isolation accepts scalar values.
type
  IsolatableScalar* = SomeNumber | bool | char | enum
  Isolated*[T] = object
    value: T

proc `=copy`*[T](dst: var Isolated[T], src: Isolated[T]) {.error.}
proc `=dup`*[T](src: Isolated[T]): Isolated[T] {.error.}

func unsafeIsolate*[T](value: sink T): Isolated[T] =
  ## The caller guarantees that transferring the payload is safe.
  Isolated[T](value: value)

func isolate*[T: IsolatableScalar](value: T): Isolated[T] =
  ## Nimony has no Isolate compiler magic. These types carry no references.
  Isolated[T](value: value)

func extract*[T: HasDefault](source: var Isolated[T]): T =
  ## Take the payload and reset the wrapper to its default payload.
  move(source.value)
