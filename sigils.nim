import sigils/[weakrefs, agents, signals, slots, core]
export weakrefs, agents, signals, slots, core

when defined(nimony):
  import sigils/threads
  export threads
else:
  import sigils/actors
  import sigils/selectors
  import sigils/collections
  import sigils/threads

  when defined(features.sigils.ipc) and not defined(features.sigils.chronos):
    {.error: "the sigils 'ipc' feature requires the 'chronos' feature".}

  when defined(features.sigils.ipc) and defined(features.sigils.chronos):
    import sigils/ipc

  export actors, selectors, threads, collections

  when defined(features.sigils.ipc) and defined(features.sigils.chronos):
    export ipc

  when not (defined(gcArc) or defined(gcOrc) or defined(gcAtomicArc) or defined(nimdoc)):
    {.error: "Sigils requires --gc:arc, --gc:orc, or --gc:atomicArc".}
