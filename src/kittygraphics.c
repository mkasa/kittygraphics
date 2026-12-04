#define _GNU_SOURCE
#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

/* ---- controlling terminal ------------------------------------------------ */

static int tty_fd = -1;
static struct termios tty_saved;
static int tty_is_raw = 0;

static int get_tty(void) {
    if (tty_fd < 0) {
        tty_fd = open("/dev/tty", O_RDWR | O_NOCTTY
#ifdef O_CLOEXEC
                      | O_CLOEXEC
#endif
        );
    }
    return tty_fd;
}

SEXP kg_tty_available(void) {
    return ScalarLogical(get_tty() >= 0);
}

/* Switch the terminal in and out of a non-canonical, non-echoing mode so that
 * replies to queries can be read without the user pressing return. */
SEXP kg_tty_raw(SEXP on) {
    int fd = get_tty();
    if (fd < 0) return ScalarLogical(0);
    if (asLogical(on)) {
        if (tty_is_raw) return ScalarLogical(1);
        if (tcgetattr(fd, &tty_saved) != 0) return ScalarLogical(0);
        struct termios raw = tty_saved;
        raw.c_lflag &= ~(ICANON | ECHO);
        raw.c_cc[VMIN] = 0;
        raw.c_cc[VTIME] = 0;
        if (tcsetattr(fd, TCSANOW, &raw) != 0) return ScalarLogical(0);
        tty_is_raw = 1;
    } else if (tty_is_raw) {
        tcsetattr(fd, TCSANOW, &tty_saved);
        tty_is_raw = 0;
    }
    return ScalarLogical(1);
}

static int write_all(int fd, const char *p, size_t n) {
    while (n > 0) {
        ssize_t w = write(fd, p, n);
        if (w < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                struct pollfd pfd = {fd, POLLOUT, 0};
                poll(&pfd, 1, 1000);
                continue;
            }
            return -1;
        }
        p += w;
        n -= (size_t) w;
    }
    return 0;
}

/* Write a raw vector, or all elements of a character vector, to the tty. */
SEXP kg_tty_write(SEXP x) {
    int fd = get_tty();
    if (fd < 0) error("no controlling terminal");
    if (TYPEOF(x) == RAWSXP) {
        if (write_all(fd, (const char *) RAW(x), (size_t) XLENGTH(x)) != 0)
            error("writing to the terminal failed: %s", strerror(errno));
    } else if (TYPEOF(x) == STRSXP) {
        for (R_xlen_t i = 0; i < XLENGTH(x); i++) {
            SEXP s = STRING_ELT(x, i);
            if (write_all(fd, CHAR(s), (size_t) LENGTH(s)) != 0)
                error("writing to the terminal failed: %s", strerror(errno));
        }
    } else {
        error("expected a raw or character vector");
    }
    return R_NilValue;
}

/* Read whatever arrives on the tty within timeout_ms; raw(0) on timeout. */
SEXP kg_tty_read(SEXP timeout_ms) {
    int fd = get_tty();
    if (fd < 0) return allocVector(RAWSXP, 0);
    struct pollfd pfd = {fd, POLLIN, 0};
    int rc = poll(&pfd, 1, asInteger(timeout_ms));
    if (rc <= 0 || !(pfd.revents & POLLIN)) return allocVector(RAWSXP, 0);
    unsigned char buf[4096];
    ssize_t n = read(fd, buf, sizeof buf);
    if (n <= 0) return allocVector(RAWSXP, 0);
    SEXP out = allocVector(RAWSXP, n);
    memcpy(RAW(out), buf, (size_t) n);
    return out;
}

/* Number of bytes of input waiting to be read from the tty. */
SEXP kg_tty_pending(void) {
    int fd = get_tty();
    int n = 0;
    if (fd < 0 || ioctl(fd, FIONREAD, &n) != 0) n = 0;
    return ScalarInteger(n);
}

/* Put bytes back at the end of the tty's input queue. Returns how many bytes
 * were put back; recent Linux kernels refuse this (dev.tty.legacy_tiocsti). */
SEXP kg_tty_stuff(SEXP x) {
    int fd = get_tty();
    R_xlen_t n = XLENGTH(x), i = 0;
#ifdef TIOCSTI
    if (fd >= 0) {
        for (; i < n; i++) {
            char c = (char) RAW(x)[i];
            if (ioctl(fd, TIOCSTI, &c) != 0) break;
        }
    }
#endif
    return ScalarInteger((int) i);
}

/* c(rows, columns, x_pixels, y_pixels), or NULL without a terminal. */
SEXP kg_tty_size(void) {
    int fd = get_tty();
    struct winsize ws;
    if (fd < 0 || ioctl(fd, TIOCGWINSZ, &ws) != 0) return R_NilValue;
    SEXP out = allocVector(INTSXP, 4);
    INTEGER(out)[0] = ws.ws_row;
    INTEGER(out)[1] = ws.ws_col;
    INTEGER(out)[2] = ws.ws_xpixel;
    INTEGER(out)[3] = ws.ws_ypixel;
    return out;
}

/* ---- POSIX shared memory ------------------------------------------------- */

/* On Linux a POSIX shared memory object "/name" is the file /dev/shm/name.
 * Using the file directly avoids needing librt with old C libraries. */
#ifdef __linux__
static int shm_path(const char *name, char *path, size_t len) {
    int n = snprintf(path, len, "/dev/shm%s", name);
    return (n > 0 && (size_t) n < len) ? 0 : -1;
}
#endif

SEXP kg_shm_write(SEXP name_, SEXP data) {
    const char *name = CHAR(STRING_ELT(name_, 0));
    if (TYPEOF(data) != RAWSXP) error("expected a raw vector");
    size_t n = (size_t) XLENGTH(data);
#ifdef __linux__
    char path[512];
    if (shm_path(name, path, sizeof path) != 0) error("invalid name");
    int fd = open(path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0600);
    if (fd < 0) error("cannot create shared memory object: %s", strerror(errno));
    if (write_all(fd, (const char *) RAW(data), n) != 0) {
        int e = errno;
        close(fd);
        unlink(path);
        error("cannot write shared memory object: %s", strerror(e));
    }
    close(fd);
#else
    int fd = shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600);
    if (fd < 0) error("cannot create shared memory object: %s", strerror(errno));
    if (ftruncate(fd, (off_t) n) != 0) {
        int e = errno;
        close(fd);
        shm_unlink(name);
        error("cannot size shared memory object: %s", strerror(e));
    }
    if (n > 0) {
        void *p = mmap(NULL, n, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (p == MAP_FAILED) {
            int e = errno;
            close(fd);
            shm_unlink(name);
            error("cannot map shared memory object: %s", strerror(e));
        }
        memcpy(p, RAW(data), n);
        munmap(p, n);
    }
    close(fd);
#endif
    return ScalarLogical(1);
}

/* Unlink objects; TRUE where the object still existed. */
SEXP kg_shm_unlink(SEXP names) {
    R_xlen_t n = XLENGTH(names);
    SEXP out = PROTECT(allocVector(LGLSXP, n));
    for (R_xlen_t i = 0; i < n; i++) {
        const char *name = CHAR(STRING_ELT(names, i));
#ifdef __linux__
        char path[512];
        LOGICAL(out)[i] =
            shm_path(name, path, sizeof path) == 0 && unlink(path) == 0;
#else
        LOGICAL(out)[i] = shm_unlink(name) == 0;
#endif
    }
    UNPROTECT(1);
    return out;
}

/* ---- helpers --------------------------------------------------------------- */

SEXP kg_base64(SEXP x) {
    static const char tbl[] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    if (TYPEOF(x) != RAWSXP) error("expected a raw vector");
    R_xlen_t n = XLENGTH(x);
    double outlen = 4.0 * (double) ((n + 2) / 3);
    if (outlen > 2147483647.0) error("data too large");
    const unsigned char *in = RAW(x);
    char *buf = R_alloc((size_t) outlen + 1, 1);
    char *o = buf;
    R_xlen_t i = 0;
    for (; i + 2 < n; i += 3) {
        uint32_t v = ((uint32_t) in[i] << 16) | ((uint32_t) in[i + 1] << 8) | in[i + 2];
        *o++ = tbl[v >> 18];
        *o++ = tbl[(v >> 12) & 63];
        *o++ = tbl[(v >> 6) & 63];
        *o++ = tbl[v & 63];
    }
    if (n - i == 1) {
        uint32_t v = (uint32_t) in[i] << 16;
        *o++ = tbl[v >> 18];
        *o++ = tbl[(v >> 12) & 63];
        *o++ = '=';
        *o++ = '=';
    } else if (n - i == 2) {
        uint32_t v = ((uint32_t) in[i] << 16) | ((uint32_t) in[i + 1] << 8);
        *o++ = tbl[v >> 18];
        *o++ = tbl[(v >> 12) & 63];
        *o++ = tbl[(v >> 6) & 63];
        *o++ = '=';
    }
    return ScalarString(mkCharLen(buf, (int) (o - buf)));
}

/* nativeRaster (packed ABGR integers, row major) -> RGBA bytes. */
SEXP kg_native_bytes(SEXP x) {
    if (TYPEOF(x) != INTSXP) error("expected an integer vector");
    R_xlen_t n = XLENGTH(x);
    SEXP out = PROTECT(allocVector(RAWSXP, n * 4));
    const int *in = INTEGER(x);
    unsigned char *o = RAW(out);
    for (R_xlen_t i = 0; i < n; i++) {
        uint32_t v = (uint32_t) in[i];
        *o++ = v & 255;
        *o++ = (v >> 8) & 255;
        *o++ = (v >> 16) & 255;
        *o++ = (v >> 24) & 255;
    }
    UNPROTECT(1);
    return out;
}

/* n random integers in [1, max], without touching R's random number stream. */
SEXP kg_random(SEXP n_, SEXP max_) {
    int n = asInteger(n_);
    uint32_t max = (uint32_t) asInteger(max_);
    if (n < 0 || max < 1) error("invalid arguments");
    SEXP out = PROTECT(allocVector(INTSXP, n));
    static uint64_t state = 0;
    int fd = open("/dev/urandom", O_RDONLY);
    for (int i = 0; i < n; i++) {
        uint32_t v;
        if (fd < 0 || read(fd, &v, sizeof v) != (ssize_t) sizeof v) {
            if (state == 0) {
                struct timespec ts;
                clock_gettime(CLOCK_REALTIME, &ts);
                state = ((uint64_t) ts.tv_nsec << 20) ^ (uint64_t) ts.tv_sec ^
                        ((uint64_t) getpid() << 40) ^ 0x9E3779B97F4A7C15ULL;
            }
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            v = (uint32_t) (state >> 16);
        }
        INTEGER(out)[i] = (int) (v % max) + 1;
    }
    if (fd >= 0) close(fd);
    UNPROTECT(1);
    return out;
}

static const R_CallMethodDef call_methods[] = {
    {"kg_tty_available", (DL_FUNC) &kg_tty_available, 0},
    {"kg_tty_raw", (DL_FUNC) &kg_tty_raw, 1},
    {"kg_tty_write", (DL_FUNC) &kg_tty_write, 1},
    {"kg_tty_read", (DL_FUNC) &kg_tty_read, 1},
    {"kg_tty_size", (DL_FUNC) &kg_tty_size, 0},
    {"kg_tty_pending", (DL_FUNC) &kg_tty_pending, 0},
    {"kg_tty_stuff", (DL_FUNC) &kg_tty_stuff, 1},
    {"kg_shm_write", (DL_FUNC) &kg_shm_write, 2},
    {"kg_shm_unlink", (DL_FUNC) &kg_shm_unlink, 1},
    {"kg_base64", (DL_FUNC) &kg_base64, 1},
    {"kg_native_bytes", (DL_FUNC) &kg_native_bytes, 1},
    {"kg_random", (DL_FUNC) &kg_random, 2},
    {NULL, NULL, 0}
};

void R_init_kittygraphics(DllInfo *dll) {
    R_registerRoutines(dll, NULL, call_methods, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
}
