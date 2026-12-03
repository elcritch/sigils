when defined(nimony):
  import sigils/nimony
  export nimony
else:
  import sigils/[weakrefs, agents, actors, signals, slots, selectors, core,
    collections, threads]

  when defined(features.sigils.ipc) and not defined(features.sigils.chronos):
    {.error: "the sigils 'ipc' feature requires the 'chronos' feature".}

  when defined(features.sigils.ipc) and defined(features.sigils.chronos):
    import sigils/ipc

  export weakrefs, agents, actors, signals, slots, selectors, threads, core, collections

  when defined(features.sigils.ipc) and defined(features.sigils.chronos):
    export ipc

  when not (defined(gcArc) or defined(gcOrc) or defined(gcAtomicArc) or defined(nimdoc)):
    {.error: "Sigils requires --gc:arc, --gc:orc, or --gc:atomicArc".}
