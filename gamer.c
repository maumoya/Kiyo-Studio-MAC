/* GAMER core for Kiyo Studio (Mac). See gamer.h and docs/GAMER-PLAN.md. */
#include "gamer.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>


/* Private flags in pbi_flags (xnu sys/proc_info.h): the process runs at Darwin background priority. */
#ifndef PROC_FLAG_DARWINBG
#define PROC_FLAG_DARWINBG 0x8000
#endif
#ifndef PROC_FLAG_EXT_DARWINBG
#define PROC_FLAG_EXT_DARWINBG 0x10000
#endif

typedef struct { pid_t pid; uint64_t start; char name[48]; } Lowered;

static Lowered g_list[GAMER_MAX];
static volatile int g_n;
static char g_journal[1024];   /* journal path of the current run, for the signal handler */
static int g_sweeps;
static double g_last_ms, g_max_ms;

void gamer_home_path(char *buf, size_t n, const char *name) {
    const char *h = getenv("HOME");
    if (!h || !*h) { struct passwd *pw = getpwuid(getuid()); h = pw ? pw->pw_dir : "/tmp"; }
    snprintf(buf, n, "%s/%s", h, name);
}

/* Case-insensitive substring. */
static int has(const char *s, const char *needle) {
    if (!s || !needle || !*needle) return 0;
    size_t k = strlen(needle);
    for (; *s; s++) if (!strncasecmp(s, needle, k)) return 1;
    return 0;
}

int gamer_never(pid_t pid, uid_t uid, const char *name, const char *path, const char *ident) {
    if (pid <= 1 || uid == 0) return 1;                     /* kernel, launchd, root */
    if (!path || !*path) return 1;                          /* cannot tell what it is: leave it */
    static const char *const sys_paths[] = {"/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/bin/",
                                            "/usr/bin/", "/Library/Apple/", "/private/var/db/", NULL};
    for (int i = 0; sys_paths[i]; i++) if (!strncmp(path, sys_paths[i], strlen(sys_paths[i]))) return 1;
    static const char *const names[] = {
        /* system */ "WindowServer", "coreaudiod", "loginwindow", "launchd", "kernel_task",
        /* security: Guardian, XProtect, Gatekeeper, Endpoint Security, any guard or antivirus */
        "guard", "defender", "antivirus", "edr", "XProtect", "syspolicyd", "endpointsecurity", "MRT",
        /* firewalls and malware tools that run as the user (seen on a real sweep: LuLu) */
        "LuLu", "Little Snitch", "BlockBlock", "OverSight", "KnockKnock", "Malwarebytes", "objective-see",
        /* VISION hosts Guardian */ "VISION",
        /* Kiyo itself: Studio, kiyoctl, its watch agent, the camera extension and its host */
        "kiyo", "KiyoDriver", NULL};
    for (int i = 0; names[i]; i++)
        if (has(name, names[i]) || has(path, names[i]) || has(ident, names[i])) return 1;
    if (ident && !strncmp(ident, "com.apple.", 10)) return 1;  /* Apple's own code */
    return 0;
}

int gamer_keep(const char *name, const char *path, const char *keep) {
    if (!keep) return 0;
    const char *p = keep;
    while (*p) {
        while (*p == ',' || *p == ' ') p++;
        const char *e = p;
        while (*e && *e != ',') e++;
        size_t k = (size_t)(e - p);
        while (k && p[k - 1] == ' ') k--;
        if (k && k < 128) {
            char w[128];
            memcpy(w, p, k); w[k] = 0;
            if (has(name, w) || has(path, w)) return 1;
        }
        p = e;
    }
    return 0;
}

static int bsd_info(pid_t pid, struct proc_bsdinfo *b) {
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, b, sizeof *b) == (int)sizeof *b;
}

uint64_t gamer_start_time(pid_t pid) {
    struct proc_bsdinfo b;
    if (!bsd_info(pid, &b)) return 0;
    return (uint64_t)b.pbi_start_tvsec * 1000000ull + b.pbi_start_tvusec;
}

int gamer_is_background(pid_t pid) {
    struct proc_bsdinfo b;
    return bsd_info(pid, &b) && (b.pbi_flags & (PROC_FLAG_DARWINBG | PROC_FLAG_EXT_DARWINBG));
}

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

/* ---- journal: one line per change, "pid start name", written before the change ---- */

static void journal_add(const char *journal, pid_t pid, uint64_t start, const char *name) {
    if (!journal || !*journal) return;
    int fd = open(journal, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0600);
    if (fd < 0) return;
    char line[160];
    char safe[48];
    snprintf(safe, sizeof safe, "%s", name ? name : "?");
    for (char *c = safe; *c; c++) if (isspace((unsigned char)*c)) *c = '_';
    int k = snprintf(line, sizeof line, "%d %llu %s\n", (int)pid, (unsigned long long)start, safe);
    if (k > 0) (void)!write(fd, line, (size_t)k);
    close(fd);
}

static void journal_rewrite(const char *journal) {
    if (!journal || !*journal) return;
    if (!g_n) { unlink(journal); return; }
    char tmp[1100];
    snprintf(tmp, sizeof tmp, "%s.new", journal);
    unlink(tmp);
    for (int i = 0; i < g_n; i++) journal_add(tmp, g_list[i].pid, g_list[i].start, g_list[i].name);
    rename(tmp, journal);
}

/* ---- lower and restore ---- */

static int on_list(pid_t pid, uint64_t start) {
    for (int i = 0; i < g_n; i++) if (g_list[i].pid == pid && g_list[i].start == start) return i;
    return -1;
}

int gamer_lower_one(pid_t pid, const char *name, const char *journal) {
    struct proc_bsdinfo b;
    if (!bsd_info(pid, &b) || b.pbi_uid != getuid()) return 0;
    uint64_t start = (uint64_t)b.pbi_start_tvsec * 1000000ull + b.pbi_start_tvusec;
    if (on_list(pid, start) >= 0) return 0;
    if (b.pbi_flags & (PROC_FLAG_DARWINBG | PROC_FLAG_EXT_DARWINBG)) return 0;  /* already background */
    if (b.pbi_nice != 0) return 0;  /* raised or lowered by someone else: never touched */
    if (g_n >= GAMER_MAX) return 0;
    if (journal && *journal) snprintf(g_journal, sizeof g_journal, "%s", journal);
    journal_add(journal, pid, start, name);
    if (setpriority(PRIO_DARWIN_PROCESS, pid, PRIO_DARWIN_BG) != 0) return 0;
    /* No renice fallback: macOS lets a user raise a nice value but never lower it back without root. */
    Lowered *l = &g_list[g_n];
    l->pid = pid; l->start = start;
    snprintf(l->name, sizeof l->name, "%s", name ? name : "?");
    g_n++;
    return 1;
}

/* Put one entry back, only if it is still the same process (same start time). */
static int put_back(pid_t pid, uint64_t start) {
    if (gamer_start_time(pid) != start) return 0;  /* gone, or the PID was reused */
    return setpriority(PRIO_DARWIN_PROCESS, pid, 0) == 0;
}

int gamer_restore_pid(pid_t pid, const char *journal) {
    for (int i = 0; i < g_n; i++) {
        if (g_list[i].pid != pid) continue;
        put_back(pid, g_list[i].start);
        g_list[i] = g_list[g_n - 1];
        g_n--;
        journal_rewrite(journal);
        return 1;
    }
    return 0;
}

int gamer_restore_all(const char *journal) {
    int done = 0;
    for (int i = 0; i < g_n; i++) done += put_back(g_list[i].pid, g_list[i].start);
    g_n = 0;
    g_sweeps = 0;
    if (journal && *journal) unlink(journal);
    return done;
}

void gamer_restore_all_signal(void) {
    /* setpriority and unlink are system calls: safe in a signal handler. No start-time check here
     * (proc_pidinfo is not on the async-signal-safe list); the PIDs were ours moments ago. */
    for (int i = 0; i < g_n; i++) setpriority(PRIO_DARWIN_PROCESS, g_list[i].pid, 0);
    g_n = 0;
    if (g_journal[0]) unlink(g_journal);
}

int gamer_replay(const char *journal) {
    FILE *f = fopen(journal, "r");
    if (!f) return 0;
    int done = 0;
    char line[256];
    while (fgets(line, sizeof line, f)) {
        int pid = 0;
        unsigned long long start = 0;
        if (sscanf(line, "%d %llu", &pid, &start) != 2 || pid <= 1) continue;
        done += put_back((pid_t)pid, (uint64_t)start);
    }
    fclose(f);
    unlink(journal);
    return done;
}

void gamer_forget(void) { g_n = 0; }
int gamer_count(void) { return g_n; }
const char *gamer_name(int i) { return i >= 0 && i < g_n ? g_list[i].name : ""; }
pid_t gamer_pid(int i) { return i >= 0 && i < g_n ? g_list[i].pid : 0; }
int gamer_sweeps(void) { return g_sweeps; }
double gamer_last_ms(void) { return g_last_ms; }
double gamer_max_ms(void) { return g_max_ms; }

/* ---- sweep ---- */

/* Never/keep decision per (PID, start time). A code-signing check per process cost 500-975 ms on a
 * 200-app sweep (budget: 20 ms), so the never list goes by path and name; the app adds the bundle id. */
#define CACHE 4096
static struct { pid_t pid; uint64_t start; signed char never; } g_cache[CACHE];

static unsigned g_keep_hash;

static unsigned hash_str(const char *k) {
    unsigned h = 2166136261u;
    for (; k && *k; k++) h = (h ^ (unsigned char)*k) * 16777619u;
    return h;
}

/* 1 = leave this process alone (never or keep), 0 = lowerable. Decided once per (pid, start, keep list). */
static int skip_cached(pid_t pid, uint64_t start, uid_t uid, const char *keep) {
    unsigned h = (unsigned)pid % CACHE;
    if (g_cache[h].pid == pid && g_cache[h].start == start) return g_cache[h].never;
    char path[PROC_PIDPATHINFO_MAXSIZE] = "";
    int r = 1;
    if (proc_pidpath(pid, path, sizeof path) > 0) {
        const char *slash = strrchr(path, '/');
        const char *name = slash ? slash + 1 : path;
        r = gamer_keep(name, path, keep) || gamer_never(pid, uid, name, path, NULL);
    }
    g_cache[h].pid = pid; g_cache[h].start = start; g_cache[h].never = (signed char)r;
    return r;
}

/* Is `pid` the game or one of its children (any depth)? */
static int in_game(pid_t pid, pid_t game, const pid_t *pids, const pid_t *ppids, int n) {
    for (int depth = 0; depth < 32 && pid > 1; depth++) {
        if (pid == game) return 1;
        pid_t up = 0;
        for (int i = 0; i < n; i++) if (pids[i] == pid) { up = ppids[i]; break; }
        pid = up;
    }
    return 0;
}

int gamer_sweep(pid_t game, pid_t front, pid_t self, const char *keep, const char *journal) {
    double t0 = now_ms();
    uid_t me = getuid();
    /* One sysctl for every process of this user: pid, parent, nice, start time. */
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)me};
    static struct kinfo_proc kp[8192];
    static pid_t pids[8192], ppids[8192];
    size_t len = sizeof kp;
    if (sysctl(mib, 4, kp, &len, NULL, 0) != 0) return 0;
    int m = (int)(len / sizeof kp[0]);
    for (int i = 0; i < m; i++) { pids[i] = kp[i].kp_proc.p_pid; ppids[i] = kp[i].kp_eproc.e_ppid; }
    unsigned kh = hash_str(keep);
    if (kh != g_keep_hash) { memset(g_cache, 0, sizeof g_cache); g_keep_hash = kh; }  /* keep list edited */
    int lowered = 0;
    for (int i = 0; i < m; i++) {
        pid_t pid = pids[i];
        if (pid <= 1 || pid == self || pid == front || pid == getpid()) continue;
        if (kp[i].kp_proc.p_nice != 0) continue;
        uint64_t start = (uint64_t)kp[i].kp_proc.p_starttime.tv_sec * 1000000ull + (uint64_t)kp[i].kp_proc.p_starttime.tv_usec;
        if (on_list(pid, start) >= 0) continue;
        if (skip_cached(pid, start, me, keep)) continue;
        if (game > 0 && in_game(pid, game, pids, ppids, m)) continue;
        if (self > 0 && in_game(pid, self, pids, ppids, m)) continue;  /* Kiyo's own helpers */
        lowered += gamer_lower_one(pid, kp[i].kp_proc.p_comm, journal);
    }
    g_sweeps++;
    g_last_ms = now_ms() - t0;
    if (g_last_ms > g_max_ms) g_max_ms = g_last_ms;
    return lowered;
}
