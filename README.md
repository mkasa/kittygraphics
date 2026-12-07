# kittygraphics

English | [日本語](README_ja.md)

An R graphics device that shows plots inside the terminal, using the
[Kitty graphics protocol](https://sw.kovidgoyal.net/kitty/graphics-protocol/).
It aims to be as easy to use as the Sixel device of
[terminalgraphics](https://codeberg.org/djvanderlaan/terminalgraphics).

```r
library(kittygraphics)
kitty()        # open the device
plot(cars)     # the plot appears below the command
```

## Installation

```r
# install.packages("remotes")
remotes::install_github("mkasa/kittygraphics")
```

or, from a clone of this repository, `R CMD INSTALL .`

The only package it depends on is ragg. A C compiler is needed. It runs on
Linux and macOS; R running natively on Windows is not supported, R inside
WSL is.

## How it works

- **Placement**: images are placed with Unicode placeholders (U+10EEEE).
  They scroll along with the text, and they stay intact inside tmux.
- **Transmission**: the package asks the terminal whether it can read a POSIX
  shared memory object made by R. If it can, images are sent through shared
  memory (`t=s`). If it cannot (over SSH, for example), they are sent inline
  (`t=d`) as zlib compressed RGBA.
- **tmux**: escape sequences are wrapped in the tmux passthrough so that they
  reach the outer terminal. The shared memory query goes the same way, so a
  local tmux gets shared memory. This needs `allow-passthrough`:

  ```tmux
  set -g allow-passthrough on
  ```

- **Image ids**: the low 24 bits of the 32 bit id are random for every image
  and go into the foreground colour of the placeholders (24 bit colour). The
  high 8 bits are the low 8 bits of the process id of R and go into the third
  diacritic. Two R processes whose process ids differ in the low 8 bits can
  never use the same id.

  When tmux does not pass 24 bit colour to the outer terminal (the client
  lacks the `RGB` feature), the colour would be reduced to 256 colours and
  the id would be damaged. The foreground colour then carries a random number
  between 1 and 255 only; the high 8 bits stay the same.

- **Resolution**: a plot is rendered with exactly the pixels of the cells it
  covers, so the terminal does not have to scale it. This needs the size of
  a cell in pixels, which `kitty_term_dim()` finds from the terminal's window
  size or by asking the terminal (`CSI 16 t`, or `CSI 14 t` and `CSI 18 t`).
  Inside tmux it always asks, through the passthrough, because tmux itself
  may not know the cell size of the outer terminal. For a WezTerm that does
  not answer, `wezterm cli` is the last resort. If plots look
  blurred, check `kitty_term_dim()`; set `kittygraphics.cell_size` if it is
  wrong, or `kittygraphics.scale` to render more pixels.

`kitty_support()` shows what was detected. `vignette("kittygraphics")`
explains all of this in more detail.

```
> kitty_support()
Kitty graphics protocol
  supported:     yes
  terminal:      wezterm (inside tmux)
  shared memory: yes
  transmission:  shm
  placement:     placeholder (rgb ids)
```

## Functions

| Function | What it does |
| --- | --- |
| `kitty(width, height, units, res, scale, ...)` | Opens the device. Without a size it takes the width of the terminal and follows changes in its size |
| `kitty_flush()` | Shows the plots that changed now (to show a plot in the middle of a function) |
| `kitty_replot()` | Shows the current plot again |
| `kitty_off()` | Shows what is left to show and closes the device |
| `kitty_image(x, cols, rows)` | Shows a PNG file or raster data |
| `kitty_clear()` | Removes the images on the screen |
| `kitty_support(refresh)` | What the terminal supports and how images are sent |
| `kitty_term_dim()` | Rows and columns of the terminal and the size of a cell in pixels |

## Options

| Option | Default | Meaning |
| --- | --- | --- |
| `kittygraphics.transmission` | `"auto"` | `"shm"` or `"direct"` fixes how images are sent |
| `kittygraphics.placement` | `"auto"` | `"cursor"` places images at the cursor instead of with placeholders (outside tmux only) |
| `kittygraphics.timeout` | `2` | Seconds to wait for the terminal to answer |
| `kittygraphics.force` | `FALSE` | Send images even when the terminal does not answer |
| `kittygraphics.compress` | `TRUE` | Compress inline transmissions |
| `kittygraphics.aspect` | `0.7` | Default aspect ratio (height / width) |
| `kittygraphics.res` | from the cell height | Resolution (ppi) |
| `kittygraphics.scale` | `1` | Image pixels per terminal pixel; `2` renders plots with twice as many pixels in each direction |
| `kittygraphics.cell_size` | found automatically | Size of a cell in pixels, `c(width, height)` |

Call `kitty_support(refresh = TRUE)` after changing an option that concerns
transmission or placement.

## Limitations

- Placeholders limit an image to 297 cells in either direction.
- Inside tmux the terminal's answers come back as key presses to the active
  pane. If the pane of R is not the active one when the first plot is drawn,
  the answers are missed; support is then inferred from the name of the
  terminal and images are sent inline (`kitty_support()` shows `assumed`).
  `kitty_support(refresh = TRUE)` detects again.
- If the terminal never reads an image sent through shared memory (tmux
  dropped the passthrough, say), the object that is left behind is removed at
  the next plot made at least 5 seconds later, or when R exits.
- The terminal's answers arrive in the same queue as typed input, such as the
  rest of a pasted script. Input that was read along with an answer is put
  back: with `tmux send-keys` inside tmux, with `TIOCSTI` elsewhere. Recent
  Linux kernels disable `TIOCSTI`, so outside tmux the queries are put off
  while input is waiting (`kitty_support()` shows `deferred`). Until then the
  terminal is taken to support graphics and images are sent inline; detection
  happens at the next plot made when no input is waiting. Calling
  `kittygraphics::kitty_support()` in `.Rprofile` gets detection done at
  startup.

## Development

`tests/` covers what can be tested without a terminal. For the rest,
`tools/fake_terminal.py` plays the part of a terminal that implements the
protocol: it runs R (or tmux running R) in a pseudo terminal, answers the
queries, and reports the images and placeholders it received.
`tools/check.sh` runs the installed package against it in a dozen situations:
local and remote terminals, with and without tmux, with a script pasted
ahead, and with the different ways of finding the cell size.

```sh
R CMD INSTALL . && tools/check.sh      # -v shows what the terminal received
```

It needs python3, and tmux for the tmux scenarios; it takes about four
minutes.
