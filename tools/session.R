library(kittygraphics); cat("PID-LOW-BYTE", Sys.getpid() %% 256, "\n"); print(kitty_support()); d <- kitty_term_dim(); cat("CELL", d[["cell_width"]], d[["cell_height"]], attr(d, "source"), "\n")
kitty(); plot(1:10)
for (i in 1:2) plot(rnorm(50), main = i)
{ par(mfrow = c(1, 2)); plot(1:3); plot(3:1) }
kitty_image(volcano / max(volcano), cols = 20)
q("no")
