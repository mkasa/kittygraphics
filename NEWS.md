# kittygraphics 0.1.0

* First release.
* `kitty()` opens a graphics device that shows plots in terminals
  implementing the Kitty graphics protocol, placed with Unicode placeholders.
* Images are sent through POSIX shared memory when the terminal runs on the
  same machine as R, and inline otherwise.
* Works inside tmux, through its passthrough.
* `kitty_image()` shows PNG files and raster data.
