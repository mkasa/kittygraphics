# ---- tmux --------------------------------------------------------------------

in_tmux <- function() nzchar(Sys.getenv("TMUX"))

# Facts about the tmux client (the outer terminal) this pane is shown on.
tmux_info <- function() {
  fields <- c("client_tty", "client_termname", "client_termtype",
              "client_termfeatures", "allow-passthrough", "client_cell_width",
              "client_cell_height", "client_height", "client_width")
  format <- paste0("#{", fields, "}", collapse = "\t")
  pane <- Sys.getenv("TMUX_PANE")
  args <- c("display-message", "-p", if (nzchar(pane)) c("-t", shQuote(pane)),
            shQuote(format))
  out <- tryCatch(
    suppressWarnings(system2("tmux", args, stdout = TRUE, stderr = FALSE)),
    error = function(e) character())
  values <- if (length(out)) strsplit(out[1], "\t", fixed = TRUE)[[1]] else character()
  values <- c(values, rep("", length(fields)))[seq_along(fields)]
  info <- as.list(values[1:5])
  names(info) <- c("tty", "termname", "termtype", "features", "passthrough")
  number <- function(x) {
    x <- suppressWarnings(as.numeric(x))
    ifelse(is.na(x), 0, x)
  }
  # Cell size of the outer terminal in pixels (0 when tmux does not know it)
  # and its size in rows and columns.
  info$cell <- number(values[6:7])
  info$size <- number(values[8:9])
  info$passthrough <- info$passthrough %in% c("on", "all")
  info$rgb <- "RGB" %in% strsplit(info$features, ",", fixed = TRUE)[[1]]
  info
}

# ---- detection ---------------------------------------------------------------

terminal_name <- function(tmux) {
  hint <- if (!is.null(tmux)) {
    paste(tmux$termtype, tmux$termname)
  } else {
    paste(Sys.getenv("TERM"), Sys.getenv("TERM_PROGRAM"),
          if (nzchar(Sys.getenv("KITTY_WINDOW_ID"))) "kitty",
          if (nzchar(Sys.getenv("GHOSTTY_RESOURCES_DIR"))) "ghostty",
          if (nzchar(Sys.getenv("WEZTERM_EXECUTABLE"))) "wezterm")
  }
  for (name in c("kitty", "ghostty", "wezterm")) {
    if (grepl(name, hint, ignore.case = TRUE)) return(name)
  }
  "unknown"
}

# Ask the terminal whether it implements the graphics protocol and whether it
# can read shared memory objects created by this process. The second answer
# is what tells a local terminal from a remote one: over ssh the object does
# not exist on the terminal's machine and the terminal reports an error.
#
# Returns NULL when the terminal could not be asked right now (`defer`, see
# tty_query()).
query_terminal <- function(tmux, timeout, defer = FALSE) {
  ids <- .Call(C_kg_random, 2L, 0xFFFFFFL)
  while (ids[1] == ids[2]) ids <- .Call(C_kg_random, 2L, 0xFFFFFFL)
  base <- c(a = "q", s = 1, v = 1, f = 24)

  queries <- gfx_command(c(base, i = ids[1], t = "d"), "AAAA")
  name <- shm_name()
  has_shm <- isTRUE(tryCatch(shm_write(name, as.raw(c(0, 0, 0))),
                             error = function(e) FALSE))
  if (has_shm) {
    on.exit(shm_unlink(name))
    queries <- c(queries, gfx_command(c(base, i = ids[2], t = "s"), base64(name)))
  }

  answer <- function(reply, id) {
    pattern <- sprintf("Gi=%d[^;\033]*;([^\033]*)", id)
    m <- regmatches(reply, regexec(pattern, reply, useBytes = TRUE))[[1]]
    if (length(m) == 2) m[2] else NA_character_
  }
  expected <- if (has_shm) ids else ids[1]

  if (tmux) {
    # tmux answers a device attributes request itself, so there is nothing to
    # mark the end of the replies; wait until all of them have arrived.
    out <- tmux_wrap(queries)
    done <- function(reply) !anyNA(vapply(expected, answer, "", reply = reply))
  } else {
    # Every terminal answers a device attributes request, and answers come in
    # order, so its reply marks the end even without graphics support.
    out <- c(queries, "\033[c")
    done <- function(reply) grepl("\033\\[\\?[0-9;]*c", reply, useBytes = TRUE)
  }
  reply <- tty_query(out, done, timeout, defer)
  if (is.null(reply)) return(NULL)
  list(graphics = answer(reply, ids[1]),
       shm = if (has_shm) answer(reply, ids[2]) else NA_character_)
}

detect_support <- function(tmux) {
  support <- list(
    supported = FALSE, reason = "", terminal = terminal_name(tmux),
    tmux = !is.null(tmux), shared_memory = FALSE, transmission = "direct",
    placement = "placeholder", color_mode = "rgb", detection = "query")
  class(support) <- "kitty_support"

  if (.Platform$OS.type != "unix" || !tty_available()) {
    support$reason <- "R is not attached to a terminal."
    return(support)
  }
  if (!is.null(tmux)) {
    if (!tmux$passthrough) {
      support$reason <- paste0(
        "tmux does not let escape sequences through to the terminal. ",
        "Run 'tmux set -g allow-passthrough on' (or add ",
        "'set -g allow-passthrough on' to tmux.conf).")
      return(support)
    }
    # Without RGB support tmux reduces 24 bit colours to the 256 colour
    # palette, which would change the image id encoded in the colour.
    if (!tmux$rgb) support$color_mode <- "256"
  }

  # Pasted commands may be waiting in the terminal's input. When they could
  # not be put back after reading the replies, the queries wait until a later
  # call; until then the terminal is taken to support graphics and images go
  # inline.
  answers <- query_terminal(!is.null(tmux),
                            getOption("kittygraphics.timeout", 2), defer = TRUE)
  if (is.null(answers)) {
    answers <- list(graphics = NA_character_, shm = NA_character_)
    support$supported <- TRUE
    support$detection <- "deferred"
  } else if (identical(answers$graphics, "OK")) {
    support$supported <- TRUE
  } else if (!is.null(tmux) && is.na(answers$graphics) &&
             support$terminal != "unknown") {
    # Replies travel back through tmux as key presses to the active pane and
    # can get lost. Trust the terminal's name, but not shared memory.
    support$supported <- TRUE
    support$detection <- "assumed"
  } else if (isTRUE(getOption("kittygraphics.force", FALSE))) {
    support$supported <- TRUE
    support$detection <- "forced"
  } else {
    support$reason <- if (is.na(answers$graphics)) {
      "The terminal did not answer a Kitty graphics protocol query."
    } else {
      paste("The terminal rejected a Kitty graphics protocol query:",
            answers$graphics)
    }
    return(support)
  }
  support$shared_memory <- identical(answers$shm, "OK")

  transmission <- match.arg(getOption("kittygraphics.transmission", "auto"),
                            c("auto", "shm", "direct"))
  support$transmission <- if (transmission == "auto") {
    if (support$shared_memory) "shm" else "direct"
  } else {
    transmission
  }
  placement <- match.arg(getOption("kittygraphics.placement", "auto"),
                         c("auto", "placeholder", "cursor"))
  # Inside tmux only placeholders work: tmux knows nothing about images but
  # does keep track of the placeholder characters.
  support$placement <- if (placement == "auto" || support$tmux) {
    "placeholder"
  } else {
    placement
  }
  support
}

#' Kitty graphics protocol support of the terminal
#'
#' Detects what the terminal R runs in can do, and how images will be sent to
#' it. The result is cached; inside tmux it is detected again when the tmux
#' client (the outer terminal) changes.
#'
#' Detection sends two queries to the terminal: one that transmits a pixel
#' inline, and one that transmits a pixel through a POSIX shared memory
#' object. The terminal can only read the latter when it runs on the same
#' machine as R, so a successful answer selects shared memory transmission and
#' anything else selects inline transmission. Inside tmux the queries go
#' through the tmux passthrough, which needs `allow-passthrough` to be on.
#'
#' The terminal's answers arrive in the same queue as typed and pasted input,
#' so input that is waiting (the rest of a pasted script, for example) is read
#' along with them and is put back afterwards. Where that is not possible
#' (outside tmux on Linux kernels that disable `TIOCSTI`), detection is put
#' off until no input is waiting: `detection` is `"deferred"`, the terminal is
#' taken to support graphics and images are sent inline until then. Calling
#' `kitty_support()` from `.Rprofile` avoids this.
#'
#' @section Options:
#' \describe{
#'   \item{`kittygraphics.transmission`}{`"auto"` (default), `"shm"` or
#'     `"direct"`.}
#'   \item{`kittygraphics.placement`}{`"auto"` (default) and `"placeholder"`
#'     place images with Unicode placeholders; `"cursor"` places them at the
#'     cursor, for terminals without placeholder support. Ignored inside
#'     tmux, where only placeholders work.}
#'   \item{`kittygraphics.timeout`}{Seconds to wait for the terminal to
#'     answer (default 2).}
#'   \item{`kittygraphics.force`}{`TRUE` to send images even when the
#'     terminal does not answer the query.}
#'   \item{`kittygraphics.compress`}{Compress inline transmissions (default
#'     `TRUE`).}
#' }
#' Call `kitty_support(refresh = TRUE)` after changing one of these.
#'
#' @param refresh Detect again instead of using the cached result. This also
#'   makes [kitty_term_dim()] find the size of a cell again.
#' @return An object of class `kitty_support`: a list with elements
#'   `supported`, `reason` (why not, if not supported), `terminal`, `tmux`,
#'   `shared_memory`, `transmission`, `placement`, `color_mode` (how the image
#'   id is encoded in placeholders) and `detection`.
#' @examples
#' # Asks the terminal, so only when there is someone to look at the answer.
#' if (interactive()) {
#'   kitty_support()
#'   kitty_support()$transmission
#' }
#' @export
kitty_support <- function(refresh = FALSE) {
  if (refresh) {
    state$cell_key <- NULL
    state$cell_query_failed <- NULL
  }
  tmux <- if (in_tmux()) tmux_info() else NULL
  key <- if (is.null(tmux)) "" else paste(tmux$tty, tmux$termtype, tmux$passthrough)
  if (refresh || is.null(state$support) || !identical(state$support_key, key) ||
      state$support$detection == "deferred") {
    state$support <- detect_support(tmux)
    state$support_key <- key
  }
  state$support
}

#' @export
print.kitty_support <- function(x, ...) {
  yn <- function(v) if (isTRUE(v)) "yes" else "no"
  cat("Kitty graphics protocol\n")
  cat("  supported:     ", yn(x$supported),
      if (x$detection != "query") paste0(" (", x$detection, ")"), "\n", sep = "")
  if (!x$supported) cat("  reason:        ", x$reason, "\n", sep = "")
  cat("  terminal:      ", x$terminal, if (x$tmux) " (inside tmux)", "\n", sep = "")
  cat("  shared memory: ", yn(x$shared_memory), "\n", sep = "")
  cat("  transmission:  ", x$transmission, "\n", sep = "")
  cat("  placement:     ", x$placement,
      if (x$placement == "placeholder") paste0(" (", x$color_mode, " ids)"),
      "\n", sep = "")
  invisible(x)
}
