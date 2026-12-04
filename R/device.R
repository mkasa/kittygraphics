# ---- geometry ----------------------------------------------------------------

# Size of the device in character cells and pixels. The pixel size is always
# a whole number of cells, so the terminal shows the image without scaling.
device_geometry <- function(width, height, units, scale = 1) {
  td <- kitty_term_dim()
  if (is.null(td)) {
    cell <- getOption("kittygraphics.cell_size", c(10, 20))
    td <- c(rows = 24, columns = 80, cell_width = cell[1], cell_height = cell[2])
  }
  cw <- td[["cell_width"]]
  ch <- td[["cell_height"]]
  max_cols <- min(td[["columns"]], max_cells)
  to_cells <- function(x, cell) if (units == "cells") x else x / cell

  if (is.null(width) && is.null(height)) {
    aspect <- getOption("kittygraphics.aspect", 0.7)
    max_rows <- min(max(4L, floor(0.75 * td[["rows"]])), max_cells)
    cols <- max_cols
    rows <- round(cols * cw * aspect / ch)
    if (rows > max_rows) {
      rows <- max_rows
      cols <- min(max_cols, round(rows * ch / aspect / cw))
    }
  } else {
    aspect <- getOption("kittygraphics.aspect", 0.7)
    cols <- if (is.null(width)) to_cells(height, ch) * ch / aspect / cw else to_cells(width, cw)
    rows <- if (is.null(height)) cols * cw * aspect / ch else to_cells(height, ch)
    cols <- min(max_cols, round(cols))
    rows <- min(max_cells, round(rows))
  }
  cols <- max(1L, as.integer(cols))
  rows <- max(1L, as.integer(rows))
  list(cols = cols, rows = rows, width = round(cols * cw * scale),
       height = round(rows * ch * scale), cell_height = ch)
}

# Pixels per inch at scale 1. The default makes 12 point text about 0.8
# cells high, close to the terminal's font.
default_res <- function(cell_height) {
  getOption("kittygraphics.res", 0.8 * cell_height * 72 / 12)
}

# ---- device bookkeeping --------------------------------------------------------

open_capture <- function(dev) {
  geometry <- device_geometry(dev$width, dev$height, dev$units, dev$scale)
  res <- if (is.null(dev$res)) default_res(geometry$cell_height) else dev$res
  res <- res * dev$scale
  capture <- do.call(ragg::agg_capture, c(
    list(width = geometry$width, height = geometry$height, units = "px", res = res),
    dev$args))
  dev$geometry <- geometry
  dev$capture <- capture
  dev$number <- as.integer(grDevices::dev.cur())
  dev$name <- names(grDevices::dev.cur())
  dev$last <- capture(native = TRUE)
  dev
}

is_open <- function(dev) {
  devices <- grDevices::dev.list()
  # The name ragg gives a capture device is unique, which tells our device
  # from another one that got the same number later.
  identical(names(devices)[match(dev$number, devices)], dev$name)
}

our_devices <- function() {
  open <- vapply(state$devices, is_open, logical(1))
  state$devices <- state$devices[open]
  state$devices
}

current_device <- function() {
  number <- as.integer(grDevices::dev.cur())
  for (dev in our_devices()) if (dev$number == number) return(dev)
  NULL
}

show_device <- function(dev, force = FALSE) {
  raster <- tryCatch(dev$capture(native = TRUE), error = function(e) NULL)
  if (is.null(raster)) return(invisible(FALSE))
  changed <- attr(raster, "changed")
  changed <- if (is.null(changed)) !identical(raster, dev$last) else isTRUE(changed)
  if (!force && !changed) return(invisible(FALSE))
  dev$last <- raster
  display_image(.Call(C_kg_native_bytes, raster), 32L, ncol(raster), nrow(raster),
                dev$geometry$cols, dev$geometry$rows)
  invisible(TRUE)
}

# Runs after every top level command: show the devices whose plot changed.
task_callback <- function(...) {
  devices <- our_devices()
  if (!length(devices)) {
    state$callback <- FALSE
    return(FALSE)
  }
  for (dev in devices) {
    tryCatch(show_device(dev), error = function(e) {
      warning("kittygraphics: ", conditionMessage(e), call. = FALSE)
    })
  }
  TRUE
}

# Runs before a plot starts. When that plot starts a new page, show the page
# that is about to be erased (plots made in a loop would otherwise be lost),
# and follow a change in the size of the terminal.
before_page <- function(new_page) {
  dev <- current_device()
  if (is.null(dev) || !new_page) return(invisible(NULL))
  tryCatch(show_device(dev), error = function(e) NULL)
  if (!dev$auto_size) return(invisible(NULL))
  geometry <- device_geometry(NULL, NULL, dev$units, dev$scale)
  if (geometry$cols == dev$geometry$cols && geometry$rows == dev$geometry$rows &&
      geometry$width == dev$geometry$width && geometry$height == dev$geometry$height) {
    return(invisible(NULL))
  }
  pars <- graphics::par(no.readonly = TRUE)
  grDevices::dev.off(dev$number)
  open_capture(dev)
  suppressWarnings(graphics::par(pars[setdiff(names(pars), c("fig", "fin", "plt", "pin"))]))
  invisible(NULL)
}

install_hooks <- function() {
  if (!isTRUE(state$callback)) {
    addTaskCallback(task_callback, name = "kittygraphics")
    state$callback <- TRUE
  }
  if (!isTRUE(state$hooks)) {
    setHook("before.plot.new", function(...) {
      dev <- current_device()
      if (!is.null(dev)) before_page(isTRUE(graphics::par("page")))
    }, "append")
    setHook("before.grid.newpage", function(...) before_page(TRUE), "append")
    state$hooks <- TRUE
  }
}

# ---- user interface ------------------------------------------------------------

#' Graphics device for terminals with the Kitty graphics protocol
#'
#' Opens a graphics device whose plots are shown in the terminal, below the
#' command that made them. Plots are rendered by [ragg::agg_capture()] and
#' are shown after every top level command that changed the plot, and before
#' a new page is started.
#'
#' The image is placed with Unicode placeholders, which keeps it in place
#' when the terminal scrolls and makes it work inside tmux. The image data is
#' sent through shared memory when the terminal runs on the same machine as R
#' and inline otherwise; see [kitty_support()].
#'
#' Without `width` and `height` the device takes the width of the terminal,
#' limited to three quarters of its height, and follows the size of the
#' terminal when a new plot is started. Sizes are rounded to whole character
#' cells, at most 297 in either direction.
#'
#' A plot is shown when the top level command that drew it has finished, so
#' a function that draws a plot and then goes on computing shows it only at
#' the end. Call [kitty_flush()] inside the function to show it at once.
#' Commands separated by `;` on one line are separate top level commands.
#'
#' @param width,height Size of the device, in `units`. Pixels are pixels of
#'   the terminal, whatever `scale` is. When only one is
#'   given the other follows from the option `kittygraphics.aspect` (height /
#'   width, default 0.7).
#' @param units `"px"` (pixels) or `"cells"` (character cells).
#' @param res Resolution in pixels per inch, which scales text and lines.
#'   The default makes text about as large as the text of the terminal; the
#'   option `kittygraphics.res` overrides it.
#' @param scale Number of image pixels per pixel of the terminal, in each
#'   direction. The plot keeps its size and looks the same, but is rendered
#'   with `scale` times as many pixels, which the terminal scales down. `1`
#'   is sharpest when the size of a cell is known exactly (see
#'   [kitty_term_dim()]); a higher value helps when it is not, at the cost of
#'   `scale^2` times as much data. The option `kittygraphics.scale` sets the
#'   default.
#' @param ... Passed on to [ragg::agg_capture()], for example `background`
#'   or `pointsize`.
#' @return The number of the device, invisibly.
#' @seealso [kitty_image()] to show an existing image.
#' @examples
#' # Needs a terminal that supports the protocol.
#' if (interactive() && kitty_support()$supported) {
#'   kitty()
#'   plot(cars)
#'   kitty_off()
#' }
#' @export
kitty <- function(width = NULL, height = NULL, units = c("px", "cells"),
                  res = NULL, scale = getOption("kittygraphics.scale", 1), ...) {
  units <- match.arg(units)
  support <- kitty_support()
  if (!support$supported) stop(support$reason, call. = FALSE)
  dev <- new.env(parent = emptyenv())
  dev$width <- width
  dev$height <- height
  dev$units <- units
  dev$res <- res
  dev$scale <- scale
  dev$args <- list(...)
  dev$auto_size <- is.null(width) && is.null(height)
  open_capture(dev)
  state$devices <- c(our_devices(), list(dev))
  install_hooks()
  invisible(dev$number)
}

#' Show or close terminal graphics devices
#'
#' `kitty_flush()` shows the plots that changed since they were last shown,
#' which is what happens automatically after every command at the R prompt.
#' `kitty_replot()` shows the plot of the current device again, changed or
#' not. `kitty_off()` shows what is left to show and closes the current
#' device.
#'
#' @return `NULL`, invisibly.
#' @examples
#' if (interactive() && kitty_support()$supported) {
#'   kitty()
#'   draw <- function() {
#'     plot(cars)
#'     kitty_flush()     # show the plot before the function returns
#'     Sys.sleep(1)
#'   }
#'   draw()
#'   kitty_replot()      # show it once more
#'   kitty_off()
#' }
#' @export
kitty_flush <- function() {
  for (dev in our_devices()) show_device(dev)
  invisible(NULL)
}

#' @rdname kitty_flush
#' @export
kitty_replot <- function() {
  dev <- current_device()
  if (is.null(dev)) stop("The current device is not a kitty() device.")
  show_device(dev, force = TRUE)
  invisible(NULL)
}

#' @rdname kitty_flush
#' @export
kitty_off <- function() {
  dev <- current_device()
  if (is.null(dev)) stop("The current device is not a kitty() device.")
  show_device(dev)
  grDevices::dev.off(dev$number)
  our_devices()
  invisible(NULL)
}
