.onLoad <- function(libname, pkgname) {
  # Remove shared memory objects the terminal never picked up. Objects sent
  # just before R exits are left alone: the terminal may not have read them
  # yet, and it removes them itself once it has.
  reg.finalizer(state, function(e) shm_sweep(grace = 2), onexit = TRUE)
}

.onUnload <- function(libpath) {
  if (isTRUE(state$callback)) removeTaskCallback("kittygraphics")
  shm_sweep(grace = 2)
  library.dynam.unload("kittygraphics", libpath)
}
