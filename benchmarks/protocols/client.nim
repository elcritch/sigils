## Import the same API directly or via Binny's generated bindings.
import sigils/[core, selectors]
when defined(protocolBindings):
  import generated_controls
else:
  import ./controls

# Most selectors in a GUI toolkit are unused by any one application.
let view = newControl(0)
view.title0 = "List"
doAssert view.label0() == "List"
doAssert view.valueAt0(1, 2) == "List"
doAssert view.visible0() and view.shouldSelect0(1)
doAssert view.mouseDown0(MouseEvent0(x: 0))
doAssert view.hasAdopted(View0)
doAssert DataSource0.requirements.len == 6
doAssert Lifecycle0.signals.len == 6
doAssert not view.respondsTo(mouseDragged0)

var checksum = 0
for index in 0 ..< controlCount():
  let control = newControl(index)
  let tag = initSelector[tuple[], int]("View" & $index & ".tag" & $index)
  checksum += control.send(tag, ())
doAssert checksum == controlCount() * (controlCount() - 1) div 2
echo "families=", controlCount(), " checksum=", checksum
