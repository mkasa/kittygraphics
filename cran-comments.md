## Submission

This is a new submission.

## Test environments

* Ubuntu 24.04 (WSL2), R 4.5.3
* GitHub Actions: ubuntu-latest (R release, devel, oldrel-1), macos-latest
  (R release)

## R CMD check results

0 errors | 0 warnings | 1 note

* New submission.

## Notes for the reviewer

* The package draws on the terminal R runs in, so it only works on Unix-alikes
  (`OS_type: unix`) and its main functions need an interactive terminal that
  implements the Kitty graphics protocol. Examples are therefore wrapped in
  `if (interactive() && kitty_support()$supported)`. The tests cover
  everything that can be tested without a terminal: the escape sequences, the
  Unicode placeholders, the image ids and the encoding of the image data.

* The package only acts on the terminal when the user calls one of its
  functions. It then
  - writes escape sequences to, and reads the terminal's replies from,
    `/dev/tty`;
  - creates POSIX shared memory objects to hand image data to a terminal on
    the same machine, as the protocol specifies. The terminal removes an
    object after reading it; objects that were never read are removed by the
    package. The test that creates such an object does not run on CRAN;
  - runs `tmux display-message` to learn about the outer terminal when R runs
    inside tmux, and `wezterm cli list` to learn the size of a character cell
    where the terminal does not report it.

* The package 'terminalgraphics' on CRAN also supports this protocol. This
  package differs in placing all images with Unicode placeholders, in
  transmitting through shared memory, and in what it does inside tmux.
