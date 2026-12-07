# kittygraphics 0.1.2

* Inside tmux, answers of the terminal to the cell size queries could be left
  unread and then turned up in R's input as if they had been typed. All
  answers are now read.
* `tools/` has a fake terminal and a script that runs the package against it,
  for testing without a real terminal.

# kittygraphics 0.1.1

* Inside tmux, `kitty_term_dim()` now always asks the outer terminal for the
  size of a cell, through the passthrough, before relying on what tmux knows.
* The size of a cell is also worked out from the size of the terminal's text
  area in pixels and in characters (`CSI 14 t` and `CSI 18 t`), for terminals
  that do not report the cell size itself.
* The wait for an answer to these queries follows `kittygraphics.timeout`,
  and a terminal that does not answer is not asked again until
  `kitty_support(refresh = TRUE)`.

# kittygraphics 0.1.0

* First release.
* `kitty()` opens a graphics device that shows plots in terminals
  implementing the Kitty graphics protocol, placed with Unicode placeholders.
* Images are sent through POSIX shared memory when the terminal runs on the
  same machine as R, and inline otherwise.
* Works inside tmux, through its passthrough.
* `kitty_image()` shows PNG files and raster data.
