## Smart pointers historically exported by Sigils.
import std/isolation
import thetos/sharedptr
from threading/smartptrs as threadingPtrs import nil

export sharedptr
export threadingPtrs.UniquePtr, threadingPtrs.newUniquePtr,
    threadingPtrs.ConstPtr
export threadingPtrs.isNil, threadingPtrs.`[]`, threadingPtrs.`[]=`,
    threadingPtrs.`$`

proc newConstPtr*[T](val: sink Isolated[T]): threadingPtrs.ConstPtr[T] {.inline.} =
  ## Construct the immutable pointer with its original backing type.
  threadingPtrs.ConstPtr[T](threadingPtrs.newSharedPtr(val))

template newConstPtr*[T](val: T): threadingPtrs.ConstPtr[T] =
  newConstPtr(isolate(val))
