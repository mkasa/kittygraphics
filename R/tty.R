ESC <- "\033"

tty_available <- function() .Call(C_kg_tty_available)

tty_write <- function(x) {
  flush(stdout())
  .Call(C_kg_tty_write, x)
  invisible(NULL)
}

# Replies of the terminal share the input queue of the tty with what the user
# typed or pasted, so reading a reply also reads the input that came before
# it. That input is put back afterwards: through tmux, or straight into the
# tty's queue where the kernel allows it.
can_restore_input <- function() {
  if (in_tmux()) return(TRUE)
  sysctl <- "/proc/sys/dev/tty/legacy_tiocsti"
  if (file.exists(sysctl)) {
    return(identical(tryCatch(readLines(sysctl, 1L, warn = FALSE),
                              error = function(e) "0"), "1"))
  }
  Sys.info()[["sysname"]] != "OpenBSD"
}

restore_input <- function(bytes) {
  if (!length(bytes)) return(invisible(NULL))
  pane <- Sys.getenv("TMUX_PANE")
  if (in_tmux() && nzchar(pane)) {
    ok <- TRUE
    for (part in split(bytes, (seq_along(bytes) - 1L) %/% 400L)) {
      status <- tryCatch(suppressWarnings(system2(
        "tmux", c("send-keys", "-t", shQuote(pane), "-H", sprintf("%02x", as.integer(part))),
        stdout = FALSE, stderr = FALSE)), error = function(e) 1L)
      ok <- ok && identical(status, 0L)
    }
    if (ok) return(invisible(NULL))
  }
  done <- .Call(C_kg_tty_stuff, bytes)
  if (done < length(bytes)) {
    warning("kittygraphics: ", length(bytes) - done, " bytes of typed or pasted ",
            "input were lost while querying the terminal.", call. = FALSE)
  }
  invisible(NULL)
}

# What the terminal sends in reply to the queries this package makes.
reply_patterns <- c("\033_G[^\033]*\033\\\\", "\033\\[\\?[0-9;]*c",
                    "\033\\[[468];[0-9]+;[0-9]+t")

# Send `out` to the terminal and collect its reply until `done(reply)` is TRUE
# or `timeout` seconds have passed. Returns the reply as a byte string.
#
# With `defer = TRUE`, when input is waiting that could not be put back
# afterwards, nothing is sent and NULL is returned.
tty_query <- function(out, done, timeout = 1, defer = FALSE) {
  if (!tty_available()) return("")
  if (defer && .Call(C_kg_tty_pending) > 0L && !can_restore_input()) return(NULL)
  if (!.Call(C_kg_tty_raw, TRUE)) return("")
  on.exit(.Call(C_kg_tty_raw, FALSE))
  tty_write(out)
  buf <- raw()
  reply <- ""
  deadline <- proc.time()[["elapsed"]] + timeout
  repeat {
    remaining <- deadline - proc.time()[["elapsed"]]
    if (remaining <= 0) break
    chunk <- .Call(C_kg_tty_read, as.integer(ceiling(min(remaining, 0.05) * 1000)))
    if (!length(chunk)) next
    buf <- c(buf, chunk)
    reply <- rawToChar(buf[buf != as.raw(0)])
    Encoding(reply) <- "bytes"
    if (done(reply)) break
  }
  rest <- reply
  for (pattern in reply_patterns) rest <- gsub(pattern, "", rest, useBytes = TRUE)
  # Still without echo, so that the terminal does not show the input twice.
  restore_input(charToRaw(rest))
  reply
}

#' Terminal dimensions
#'
#' Size of the terminal in character cells and the size of one cell in
#' pixels.
#'
#' The pixel size of a cell decides how many pixels a plot gets, so a wrong
#' value makes the terminal scale the image, which blurs it. The size is
#' taken from, in this order:
#' \enumerate{
#'   \item the option `kittygraphics.cell_size` (`c(width, height)`);
#'   \item outside tmux, the window size of the terminal, when it includes
#'     pixels;
#'   \item the terminal's answer to a query: for the size of a cell
#'     (`CSI 16 t`) or, failing that, for the size of its text area in pixels
#'     and in characters (`CSI 14 t` and `CSI 18 t`). Inside tmux the query
#'     goes through the passthrough, so it is the outer terminal that
#'     answers;
#'   \item inside tmux, the window size of the pane, when tmux knows the cell
#'     size of the outer terminal (it reports a made up size of 16 x 32
#'     otherwise);
#'   \item for WezTerm, the output of `wezterm cli list`;
#'   \item the size tmux made up, or 10 x 20.
#' }
#' A size that had to be asked for is cached until the number of rows or
#' columns of the terminal changes. A terminal that did not answer is not
#' asked again until `kitty_support(refresh = TRUE)` is called.
#'
#' @return A named integer vector with elements `rows`, `columns`, `cell_width`
#'   and `cell_height`, or `NULL` when R has no controlling terminal. The
#'   attribute `"source"` tells where the cell size came from: `"option"`,
#'   `"terminal"`, `"tmux"`, `"query"`, `"wezterm"` or `"default"`.
#' @examples
#' if (interactive()) {
#'   kitty_term_dim()
#' }
#' @export
kitty_term_dim <- function() {
  size <- .Call(C_kg_tty_size)
  if (is.null(size) || size[1] <= 0 || size[2] <= 0) return(NULL)
  cell <- cell_size(size)
  px <- pmax(1L, as.integer(round(cell$size)))
  structure(c(rows = size[1], columns = size[2], cell_width = px[1],
              cell_height = px[2]), source = cell$source)
}

cell_size <- function(size) {
  option <- getOption("kittygraphics.cell_size")
  if (!is.null(option)) return(list(size = option, source = "option"))
  reported <- if (size[3] > 0 && size[4] > 0) c(size[3] / size[2], size[4] / size[1])
  if (!in_tmux() && !is.null(reported)) {
    return(list(size = reported, source = "terminal"))
  }

  key <- paste(size[1], size[2])
  if (identical(state$cell_key, key)) return(state$cell)
  tmux <- if (in_tmux()) tmux_info() else NULL
  cell <- NULL
  if (!isTRUE(state$cell_query_failed)) {
    answer <- query_cell_size(tmux)
    # NULL: the terminal could not be asked now; try again next time.
    if (is.null(answer)) {
      return(list(size = if (is.null(reported)) c(10, 20) else reported,
                  source = "default"))
    }
    if (anyNA(answer)) {
      state$cell_query_failed <- TRUE
    } else {
      cell <- list(size = answer, source = "query")
    }
  }
  if (is.null(cell) && !is.null(tmux) && all(tmux$cell > 0) && !is.null(reported)) {
    cell <- list(size = reported, source = "tmux")
  }
  if (is.null(cell) && terminal_name(tmux) == "wezterm") {
    answer <- wezterm_cell_size(if (is.null(tmux)) size[1:2] else tmux$size)
    if (!is.null(answer)) cell <- list(size = answer, source = "wezterm")
  }
  if (is.null(cell)) {
    cell <- list(size = if (is.null(reported)) c(10, 20) else reported,
                 source = "default")
  }
  state$cell_key <- key
  state$cell <- cell
  cell
}

# Ask the terminal for the size of a cell in pixels: directly (CSI 16 t), and
# as the size of its text area in pixels (CSI 14 t) and in characters
# (CSI 18 t), for terminals that only answer those. Inside tmux the queries go
# through the passthrough, to the outer terminal.
#
# Returns c(width, height); NA when the terminal does not answer; NULL when
# it cannot be asked now (see tty_query()).
query_cell_size <- function(tmux = NULL) {
  none <- c(NA_real_, NA_real_)
  if (!is.null(tmux) && !tmux$passthrough) return(none)
  parse <- function(reply, code) {
    pattern <- sprintf("\033\\[%d;([0-9]+);([0-9]+)t", code)
    m <- regmatches(reply, regexec(pattern, reply, useBytes = TRUE))[[1]]
    if (length(m) == 3) as.numeric(m[2:3]) else NULL
  }
  cell_size <- function(reply) {
    cell <- parse(reply, 6)                       # height; width of a cell
    if (!is.null(cell) && all(cell > 0)) return(rev(cell))
    pixels <- parse(reply, 4)                     # height; width in pixels
    chars <- parse(reply, 8)                      # rows; columns
    if (!is.null(pixels) && !is.null(chars) && all(pixels > 0) && all(chars > 0)) {
      return(rev(pixels / chars))
    }
    NULL
  }
  # All answers have to be read, or the ones left over end up in R's input as
  # if they were typed. So a last query is added that marks the end, to which
  # the terminal replies after it has replied to the others.
  queries <- c("\033[16t", "\033[14t", "\033[18t")
  if (is.null(tmux)) {
    # Every terminal answers a device attributes request.
    out <- c(queries, "\033[c")
    done <- function(reply) grepl("\033\\[\\?[0-9;]*c", reply, useBytes = TRUE)
  } else {
    # tmux answers that request itself, so inside tmux the mark is a graphics
    # query, which the terminals this package works with answer.
    id <- .Call(C_kg_random, 1L, 0xFFFFFFL)
    mark <- gfx_command(c(a = "q", s = 1, v = 1, f = 24, i = id, t = "d"), "AAAA")
    out <- tmux_wrap(c(queries, mark))
    done <- function(reply) grepl(sprintf("Gi=%d[^;\033]*;", id), reply, useBytes = TRUE)
  }
  reply <- tty_query(out, done, getOption("kittygraphics.timeout", 2), defer = TRUE)
  if (is.null(reply)) return(NULL)
  cell <- cell_size(reply)
  if (is.null(cell)) none else cell
}

is_wsl <- function() {
  nzchar(Sys.getenv("WSL_DISTRO_NAME")) || nzchar(Sys.getenv("WSL_INTEROP"))
}

# Cell size according to WezTerm itself. `dim` is c(rows, columns) of the
# terminal R is shown in, to pick its pane from the list; all panes of a
# window share a font, so any pane does when none matches.
wezterm_cell_size <- function(dim = NULL) {
  commands <- if (is_wsl()) c("wezterm.exe", "wezterm") else "wezterm"
  for (command in commands) {
    if (!nzchar(Sys.which(command))) next
    out <- tryCatch(suppressWarnings(system2(
      command, c("cli", "list", "--format", "json"), stdout = TRUE,
      stderr = FALSE, timeout = 5)), error = function(e) character())
    panes <- parse_wezterm_panes(paste(out, collapse = "\n"))
    if (is.null(panes)) next
    match <- if (is.null(dim)) integer() else {
      which(panes[, "rows"] == dim[1] & panes[, "cols"] == dim[2])
    }
    pane <- panes[if (length(match)) match[1] else 1L, ]
    return(c(pane[["pixel_width"]] / pane[["cols"]],
             pane[["pixel_height"]] / pane[["rows"]]))
  }
  NULL
}

parse_wezterm_panes <- function(json) {
  field <- function(name) {
    m <- regmatches(json, gregexpr(sprintf('"%s"\\s*:\\s*[0-9]+', name), json))[[1]]
    as.numeric(sub(".*:\\s*", "", m))
  }
  panes <- lapply(c(rows = "rows", cols = "cols", pixel_width = "pixel_width",
                    pixel_height = "pixel_height"), field)
  n <- lengths(panes)
  if (n[1] == 0 || any(n != n[1])) return(NULL)
  panes <- do.call(cbind, panes)
  panes <- panes[panes[, "rows"] > 0 & panes[, "cols"] > 0 &
                   panes[, "pixel_width"] > 0 & panes[, "pixel_height"] > 0, , drop = FALSE]
  if (nrow(panes)) panes else NULL
}
