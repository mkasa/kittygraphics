state <- new.env(parent = emptyenv())

# ---- escape sequences --------------------------------------------------------

# One graphics command: control keys (named vector) plus an optional payload.
gfx_command <- function(control, payload = "") {
  keys <- paste0(names(control), "=", control, collapse = ",")
  paste0(ESC, "_G", keys, if (nzchar(payload)) ";", payload, ESC, "\\")
}

# Wrap escape sequences so that tmux hands them to the outer terminal.
tmux_wrap <- function(x) {
  paste0(ESC, "Ptmux;", gsub(ESC, paste0(ESC, ESC), x, fixed = TRUE), ESC, "\\")
}

base64 <- function(x) {
  if (is.character(x)) x <- charToRaw(x)
  .Call(C_kg_base64, x)
}

split_chunks <- function(x, size = 4096L) {
  n <- nchar(x, type = "bytes")
  if (n <= size) return(x)
  starts <- seq.int(1L, n, by = size)
  substring(x, starts, pmin(starts + size - 1L, n))
}

format_id <- function(id) sprintf("%.0f", id)

# ---- image ids ---------------------------------------------------------------

# The image id is a 32 bit number. Its three low bytes are random for every
# image and are encoded in the foreground colour of the placeholder cells; its
# high byte is the low byte of the process id of R and is encoded in the third
# diacritic. Two R processes whose process ids differ in the low byte can
# therefore never produce the same id.
#
# When only 256 colours reach the terminal (tmux without RGB support) the
# colour can carry a single byte, so only that byte is random.
new_image_id <- function(color_mode = "rgb") {
  low <- .Call(C_kg_random, 1L, if (color_mode == "rgb") 0xFFFFFFL else 255L)
  (Sys.getpid() %% 256) * 2^24 + low
}

# ---- Unicode placeholders ----------------------------------------------------

# The text that makes the terminal draw image `id` in a cols x rows box.
# Every cell carries its row, its column and the high byte of the id, so the
# image survives partial redraws of a line (as tmux does).
placeholder_text <- function(id, cols, rows, color_mode = "rgb") {
  high <- id %/% 2^24
  low <- id %% 2^24
  colour <- if (color_mode == "rgb") {
    sprintf("38;2;%d;%d;%d", low %/% 65536, (low %/% 256) %% 256, low %% 256)
  } else {
    sprintf("38;5;%d", low)
  }
  columns <- paste0(diacritics[seq_len(cols)], diacritics[high + 1])
  lines <- vapply(seq_len(rows), function(row) {
    paste0(placeholder_char, diacritics[row], columns, collapse = "")
  }, character(1))
  paste0("\r", ESC, "[", colour, "m", lines, ESC, "[39m\n", collapse = "")
}

# ---- shared memory -----------------------------------------------------------

# macOS limits the name of a shared memory object to 31 characters.
shm_name <- function() {
  sprintf("/kg-%x-%06x%06x", Sys.getpid(), .Call(C_kg_random, 1L, 0xFFFFFFL),
          .Call(C_kg_random, 1L, 0xFFFFFFL))
}

shm_write <- function(name, data) .Call(C_kg_shm_write, name, data)

shm_unlink <- function(names) {
  if (length(names)) .Call(C_kg_shm_unlink, names)
  invisible(NULL)
}

# The terminal unlinks a shared memory object once it has read it. Should it
# never read one (a passthrough dropped by tmux, say) the object would stay
# around, so objects are remembered and removed after a grace period.
shm_remember <- function(name) {
  state$shm[[name]] <- proc.time()[["elapsed"]]
}

shm_sweep <- function(grace = 5) {
  if (!length(state$shm)) return(invisible(NULL))
  old <- proc.time()[["elapsed"]] - unlist(state$shm) >= grace
  shm_unlink(names(state$shm)[old])
  state$shm <- state$shm[!old]
  invisible(NULL)
}

# ---- transmission ------------------------------------------------------------

# Escape sequences that transmit an image and, with `placement =
# "placeholder"`, create the virtual placement that the placeholders refer to.
#   data    raw vector: RGBA (format 32), RGB (24) or a PNG file (100)
transmit_sequences <- function(data, format, width, height, id, cols, rows,
                               support, placement = "placeholder") {
  control <- c(a = "T", q = "2", f = format, i = format_id(id))
  if (format != 100) control <- c(control, s = width, v = height)
  control <- c(control, c = cols, r = rows)
  if (placement == "placeholder") control <- c(control, U = "1")
  wrap <- if (support$tmux) tmux_wrap else identity

  if (support$transmission == "shm") {
    name <- shm_name()
    ok <- tryCatch(shm_write(name, data), error = function(e) FALSE)
    if (isTRUE(ok)) {
      shm_remember(name)
      control <- c(control, t = "s", S = length(data))
      return(wrap(gfx_command(control, base64(name))))
    }
  }

  if (format != 100 && isTRUE(getOption("kittygraphics.compress", TRUE))) {
    data <- memCompress(data, "gzip")
    control <- c(control, o = "z")
  }
  chunks <- split_chunks(base64(data))
  n <- length(chunks)
  out <- character(n)
  for (k in seq_len(n)) {
    more <- c(m = as.integer(k < n))
    out[k] <- gfx_command(if (k == 1L) c(control, more) else more, chunks[k])
  }
  wrap(out)
}

# Show an image at the cursor and move the cursor below it.
display_image <- function(data, format, width, height, cols, rows) {
  support <- kitty_support()
  if (!support$supported) stop(support$reason, call. = FALSE)
  td <- kitty_term_dim()
  if (!is.null(td)) cols <- min(cols, td[["columns"]])
  cols <- max(1L, min(as.integer(cols), max_cells))
  rows <- max(1L, min(as.integer(rows), max_cells))

  shm_sweep()
  id <- new_image_id(support$color_mode)
  out <- transmit_sequences(data, format, width, height, id, cols, rows,
                            support, support$placement)
  out <- c(out, if (support$placement == "placeholder") {
    placeholder_text(id, cols, rows, support$color_mode)
  } else {
    "\n"
  })
  tty_write(out)
  invisible(id)
}
