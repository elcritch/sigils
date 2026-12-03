template subscriptionBound*[Name, Subscription](
    subs: seq[tuple[signal: Name, subscription: Subscription]], name: Name,
    compare: proc(a, b: Name): int {.inline, gcsafe, noSideEffect, raises: [].},
    upper: static bool
): int =
  ## Find the first entry at or after the name in a sequence sorted by `compare`.
  ## With `upper`, find the first entry strictly after the name.
  block:
    var lo = 0
    var hi = subs.len
    while lo < hi:
      let mid = (lo + hi) shr 1
      let order = compare(subs[mid].signal, name)
      if order < 0 or (upper and order == 0):
        lo = mid + 1
      else:
        hi = mid
    lo
