## Time calls separately from the compilation and size benchmark.
import std/[monotimes, times]
import sigils/[core, hom, selectors]
when defined(protocolBindings):
  import generated_controls
else:
  import ./controls

const callIterations {.intdefine.} = 2_000_000
static: doAssert callIterations > 0

template measure(label: string, expected: int, expression: untyped) =
  block:
    var checksum = 0
    let start = getMonoTime()
    for i {.inject.} in 0 ..< callIterations:
      checksum += expression
    let elapsed = (getMonoTime() - start).inNanoseconds
    doAssert checksum == expected
    echo label, " ns/call=", elapsed.float / callIterations.float

proc run() =
  let
    view = newControl(0)
    title = "List " & $controlCount()
  view.tag0 = 7
  view.title0 = title
  var event = MouseEvent0(text: title)

  measure("getter", 7 * callIterations):
    view.tag0()
  measure("single", callIterations):
    int(view.shouldSelect0(i))
  measure("pair", callIterations):
    int(view.hitTest0(i, i + 1))
  measure("event", callIterations):
    event.y = i
    event.x = 7
    int(view.mouseDown0(event))
  measure("string", title.len * callIterations):
    view.valueAt0(i, 0).len
  measure("setter", callIterations):
    view.tag0 = i
    1
  doAssert view.tag0() == callIterations - 1
  # Include the single-receiver snapshot and reply allocation.
  measure("collect", callIterations):
    int([view].collectSend(hitTest0(i, i + 1))[0].get())

run()
