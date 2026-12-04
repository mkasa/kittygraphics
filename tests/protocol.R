# Tests of the parts that need no terminal.
library(kittygraphics)
kg <- asNamespace("kittygraphics")

# base64
stopifnot(
  kg$base64("") == "",
  kg$base64("f") == "Zg==",
  kg$base64("fo") == "Zm8=",
  kg$base64("foobar") == "Zm9vYmFy",
  kg$base64(as.raw(c(0, 0, 0))) == "AAAA",
  kg$base64(as.raw(255:250)) == "//79/Pv6")

# graphics commands and the tmux passthrough
cmd <- kg$gfx_command(c(a = "T", f = 32, i = "7"), "QUJD")
stopifnot(
  cmd == "\033_Ga=T,f=32,i=7;QUJD\033\\",
  kg$gfx_command(c(a = "d")) == "\033_Ga=d\033\\",
  kg$tmux_wrap(cmd) == "\033Ptmux;\033\033_Ga=T,f=32,i=7;QUJD\033\033\\\033\\")

# chunking
chunks <- kg$split_chunks(strrep("x", 10000))
stopifnot(identical(nchar(chunks), c(4096L, 4096L, 1808L)),
          identical(kg$split_chunks("abc"), "abc"))

# diacritics: 297 distinct combining characters, sorted, in kitty's order
stopifnot(
  length(kg$diacritics) == 297,
  !is.unsorted(kg$diacritic_codes, strictly = TRUE),
  kg$diacritic_codes[1:3] == c(0x0305, 0x030D, 0x030E),
  kg$diacritic_codes[297] == 0x1D244)

# image ids: random low 24 bits, low byte of the process id on top
ids <- vapply(1:200, function(i) kg$new_image_id("rgb"), 0)
stopifnot(
  all(ids %/% 2^24 == Sys.getpid() %% 256),
  all(ids %% 2^24 >= 1), all(ids < 2^32),
  length(unique(ids)) > 190)
ids <- vapply(1:200, function(i) kg$new_image_id("256"), 0)
stopifnot(all(ids %/% 2^24 == Sys.getpid() %% 256),
          all(ids %% 2^24 >= 1), all(ids %% 2^24 <= 255))
stopifnot(kg$format_id(4294967295) == "4294967295")

# placeholders
id <- 0xAB * 2^24 + 0x010203
text <- kg$placeholder_text(id, cols = 3, rows = 2)
lines <- strsplit(text, "\n", fixed = TRUE)[[1]]
d <- kg$diacritics
cell <- function(row, col) paste0(kg$placeholder_char, d[row + 1], d[col + 1], d[0xAB + 1])
stopifnot(
  length(lines) == 2,
  lines[1] == paste0("\r\033[38;2;1;2;3m", cell(0, 0), cell(0, 1), cell(0, 2), "\033[39m"),
  lines[2] == paste0("\r\033[38;2;1;2;3m", cell(1, 0), cell(1, 1), cell(1, 2), "\033[39m"))
text <- kg$placeholder_text(0xAB * 2^24 + 200, cols = 1, rows = 1, color_mode = "256")
stopifnot(text == paste0("\r\033[38;5;200m", cell(0, 0), "\033[39m\n"))

# nativeRaster to RGBA bytes
native <- structure(c(0x04030201L, -1L), dim = c(1L, 2L), class = "nativeRaster")
stopifnot(identical(.Call(kg$C_kg_native_bytes, native),
                    as.raw(c(1, 2, 3, 4, 255, 255, 255, 255))))
img <- kg$image_bytes(as.raster(matrix(c("#FF0000", "#00FF00", "#0000FF", "#FFFFFF"), 2)))
stopifnot(img$width == 2, img$height == 2, length(img$data) == 16,
          identical(img$data[1:8], as.raw(c(255, 0, 0, 255, 0, 0, 255, 255))))

# inline transmission
support <- list(tmux = FALSE, transmission = "direct")
data <- as.raw(rep(1:4, 5000))
out <- kg$transmit_sequences(data, 32L, 100, 50, 5, 10, 4, support)
stopifnot(length(out) == 1,
          startsWith(out, "\033_Ga=T,q=2,f=32,i=5,s=100,v=50,c=10,r=4,U=1,o=z,m=0;"))
payload <- sub("\033\\\\$", "", sub("^[^;]*;", "", out))
stopifnot(identical(memDecompress(base64enc_free <- {
  tbl <- c(LETTERS, letters, 0:9, "+", "/")
  v <- match(strsplit(gsub("=", "", payload), "")[[1]], tbl) - 1L
  bits <- as.integer(t(sapply(5:0, function(k) bitwAnd(bitwShiftR(v, k), 1L))))
  bits <- bits[seq_len(8 * (length(bits) %/% 8))]
  as.raw(colSums(matrix(bits, 8) * 2^(7:0)))
}, "gzip"), data))

set.seed(1)
noise <- as.raw(sample(0:255, 9000, TRUE))
options(kittygraphics.compress = FALSE)
out <- kg$transmit_sequences(noise, 24L, 60, 50, 5, 10, 4, support, "cursor")
stopifnot(length(out) == 3,
          startsWith(out[1], "\033_Ga=T,q=2,f=24,i=5,s=60,v=50,c=10,r=4,m=1;"),
          startsWith(out[2], "\033_Gm=1;"), startsWith(out[3], "\033_Gm=0;"))
out <- kg$transmit_sequences(noise, 24L, 60, 50, 5, 10, 4,
                             list(tmux = TRUE, transmission = "direct"))
stopifnot(all(startsWith(out, "\033Ptmux;\033\033_G")),
          all(endsWith(out, "\033\033\\\033\\")))

# shared memory. This creates an object outside the temporary directory of
# the session, so it is left out where NOT_CRAN is not set.
if (identical(Sys.getenv("NOT_CRAN"), "true")) {
  name <- kg$shm_name()
  stopifnot(grepl("^/kg-[0-9a-f]+-[0-9a-f]{12}$", name), nchar(name) <= 31)
  can_shm <- tryCatch(kg$shm_write(name, as.raw(1:3)), error = function(e) FALSE)
  if (isTRUE(can_shm)) {
    stopifnot(isTRUE(.Call(kg$C_kg_shm_unlink, name)),
              !isTRUE(.Call(kg$C_kg_shm_unlink, name)))

    out <- kg$transmit_sequences(data, 32L, 100, 50, 5, 10, 4,
                                 list(tmux = FALSE, transmission = "shm"))
    stopifnot(grepl("^\033_Ga=T,q=2,f=32,i=5,s=100,v=50,c=10,r=4,U=1,t=s,S=20000;", out))
    name <- names(kg$state$shm)
    stopifnot(length(name) == 1)
    if (dir.exists("/dev/shm")) {
      path <- file.path("/dev/shm", sub("^/", "", name))
      stopifnot(file.exists(path),
                identical(readBin(path, "raw", 30000), data),
                file.info(path)$mode == as.octmode("600"))
    }
    kg$shm_sweep(grace = 60)
    stopifnot(length(kg$state$shm) == 1)
    kg$shm_sweep(grace = 0)
    stopifnot(length(kg$state$shm) == 0,
              !isTRUE(.Call(kg$C_kg_shm_unlink, name)))
  }
}

# PNG header
png <- tempfile(fileext = ".png")
grDevices::png(png, width = 323, height = 245)
plot.new()
invisible(dev.off())
stopifnot(identical(kg$png_size(png), c(width = 323, height = 245)))

# output of 'wezterm cli list --format json'
json <- '[{"pane_id": 2, "size": {"rows": 66, "cols": 202, "pixel_width": 2222,
  "pixel_height": 1386, "dpi": 144}, "cursor_x": 4},
 {"pane_id": 3, "size": {"rows": 30, "cols": 100, "pixel_width": 1100,
  "pixel_height": 630, "dpi": 144}}]'
panes <- kg$parse_wezterm_panes(json)
stopifnot(nrow(panes) == 2,
          panes[1, "pixel_width"] / panes[1, "cols"] == 11,
          panes[1, "pixel_height"] / panes[1, "rows"] == 21,
          is.null(kg$parse_wezterm_panes("")),
          is.null(kg$parse_wezterm_panes("not json")))

# device geometry: whole cells, scaled pixels
options(kittygraphics.cell_size = c(11, 21))
g <- kg$device_geometry(40, 10, "cells")
stopifnot(g$width == 440, g$height == 210)
g <- kg$device_geometry(40, 10, "cells", scale = 2)
stopifnot(g$cols == 40, g$rows == 10, g$width == 880, g$height == 420)
options(kittygraphics.cell_size = NULL)
