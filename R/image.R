png_size <- function(file) {
  header <- readBin(file, "raw", 24L)
  signature <- as.raw(c(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a))
  if (length(header) < 24L || !identical(header[1:8], signature)) {
    stop("'", file, "' is not a PNG file.", call. = FALSE)
  }
  be <- function(b) sum(as.integer(b) * 256^(3:0))
  c(width = be(header[17:20]), height = be(header[21:24]))
}

# Raster data as list(data = <raw>, format, width, height).
image_bytes <- function(x) {
  if (inherits(x, "nativeRaster")) {
    return(list(data = .Call(C_kg_native_bytes, x), format = 32L,
                width = ncol(x), height = nrow(x)))
  }
  if (!grDevices::is.raster(x)) x <- grDevices::as.raster(x)
  rgba <- grDevices::col2rgb(t(as.matrix(x)), alpha = TRUE)
  list(data = as.raw(rgba), format = 32L, width = ncol(x), height = nrow(x))
}

#' Show an image in the terminal
#'
#' Shows a PNG file or raster data at the cursor, using the Kitty graphics
#' protocol.
#'
#' By default the image is shown at its own size, rounded up to whole
#' character cells, and is scaled down when it is wider than the terminal.
#' The image keeps its aspect ratio inside the cells it is given.
#'
#' @param x The name of a PNG file, a `raster` or `nativeRaster` object, or
#'   anything [grDevices::as.raster()] accepts, such as a matrix or an array
#'   with values between 0 and 1.
#' @param cols,rows Number of character cells to show the image in. When only
#'   one is given the other follows from the aspect ratio of the image.
#' @return `NULL`, invisibly.
#' @examples
#' if (interactive() && kitty_support()$supported) {
#'   # a matrix as a grey scale image, 40 cells wide
#'   kitty_image(volcano / max(volcano), cols = 40)
#'
#'   # a PNG file
#'   file <- tempfile(fileext = ".png")
#'   png(file, width = 400, height = 300)
#'   plot(cars)
#'   dev.off()
#'   kitty_image(file)
#' }
#' @export
kitty_image <- function(x, cols = NULL, rows = NULL) {
  if (is.character(x) && length(x) == 1L) {
    size <- png_size(x)
    img <- list(data = readBin(x, "raw", file.size(x)), format = 100L,
                width = size[["width"]], height = size[["height"]])
  } else {
    img <- image_bytes(x)
  }
  td <- kitty_term_dim()
  if (is.null(td)) stop("R is not attached to a terminal.", call. = FALSE)
  cw <- td[["cell_width"]]
  ch <- td[["cell_height"]]
  if (is.null(cols) && is.null(rows)) cols <- ceiling(img$width / cw)
  limit <- min(td[["columns"]], max_cells)
  if (!is.null(cols)) {
    cols <- min(cols, limit)
    if (is.null(rows)) rows <- ceiling(cols * cw * img$height / img$width / ch)
  } else {
    cols <- min(limit, ceiling(rows * ch * img$width / img$height / cw))
  }
  display_image(img$data, img$format, img$width, img$height, cols, rows)
  invisible(NULL)
}

#' Remove images from the terminal
#'
#' Deletes all images that are visible on the screen, and frees the memory
#' the terminal uses for them.
#'
#' @return `NULL`, invisibly.
#' @examples
#' if (interactive() && kitty_support()$supported) {
#'   kitty_image(volcano / max(volcano), cols = 20)
#'   kitty_clear()
#' }
#' @export
kitty_clear <- function() {
  support <- kitty_support()
  if (!support$supported) stop(support$reason, call. = FALSE)
  out <- gfx_command(c(a = "d", d = "A", q = "2"))
  tty_write(if (support$tmux) tmux_wrap(out) else out)
  invisible(NULL)
}
